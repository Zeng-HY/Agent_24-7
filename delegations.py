"""Cross-assistant conversation relationships."""
from contextlib import contextmanager
from datetime import datetime
import json
import re
import sqlite3
import threading
import time
from pathlib import Path

import app_paths

PRIORITY = {'explicit': 3, 'teleply_new': 3, 'hook_env': 2, 'inferred': 1}
ENV_APPS = {'ANTIGRAVITY_CONVERSATION_ID': 'antigravity', 'DSH_SESSION_ID': 'deepseek',
            'CLAUDE_SESSION_ID': 'claude', 'CODEX_THREAD_ID': 'codex'}
TAIL = 128 * 1024


def endpoint(value):
    if not isinstance(value, dict):
        raise ValueError('对话标识无效')
    app, tid = value.get('app'), value.get('id')
    if not isinstance(app, str) or not re.fullmatch(r'[a-z][a-z0-9_-]{0,63}', app):
        raise ValueError('助手标识无效')
    if not isinstance(tid, str) or not tid.strip() or len(tid) > 256 or tid != tid.strip():
        raise ValueError('对话编号无效')
    return app, tid


def relation_endpoint(record, role):
    if not isinstance(record, dict):
        raise ValueError('关系记录无效')
    if role in record:
        return endpoint(record[role])
    return endpoint({'app': record.get(role + '_app'), 'id': record.get(role + '_id')})


def key(row):
    return row['app'], row['id']


def order(row):
    return -(row.get('updated') or 0), *key(row)


def walk(rows):
    stack = list(reversed(rows))
    while stack:
        row = stack.pop()
        yield row
        stack.extend(reversed(row.get('children', [])))


class Delegations:
    def __init__(self, path=None):
        self.path = Path(path or app_paths.DATA / 'delegations.sqlite')
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.feed = self.path.with_name('delegation-links.jsonl')
        self.feed_lock = threading.Lock()
        self.scan_lock = threading.Lock()
        self.last_scan = float('-inf')
        with self.db() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS links(child_app TEXT,child_id TEXT,parent_app TEXT,parent_id TEXT,
                    source TEXT,label TEXT,created_at INTEGER,PRIMARY KEY(child_app,child_id));
                CREATE TABLE IF NOT EXISTS unlinked(child_app TEXT,child_id TEXT,at INTEGER,PRIMARY KEY(child_app,child_id));
            """)

    @contextmanager
    def db(self):
        db = sqlite3.connect(self.path)
        db.row_factory = sqlite3.Row
        try:
            with db:
                yield db
        finally:
            db.close()

    def record_link(self, child_app, child_id, parent_app, parent_id, source='explicit', label=''):
        self.import_feed()
        with self.db() as db:
            db.execute('BEGIN IMMEDIATE')
            return self._record(db, child_app, child_id, parent_app, parent_id, source, label)

    @staticmethod
    def _record(db, child_app, child_id, parent_app, parent_id, source, label):
        child = endpoint({'app': child_app, 'id': child_id})
        parent = endpoint({'app': parent_app, 'id': parent_id})
        if source not in PRIORITY or not isinstance(label, str):
            raise ValueError('关系来源或标签无效')
        if child_app == parent_app:
            return False
        if PRIORITY[source] < 3 and db.execute('SELECT 1 FROM unlinked WHERE child_app=? AND child_id=?', child).fetchone():
            return False
        old = db.execute('SELECT * FROM links WHERE child_app=? AND child_id=?', child).fetchone()
        if old and (source == 'inferred' or PRIORITY[old['source']] > PRIORITY[source] or
                    (old['parent_app'], old['parent_id'], old['source'], old['label']) == (*parent, source, label)):
            return False
        db.execute('DELETE FROM unlinked WHERE child_app=? AND child_id=?', child)
        db.execute('INSERT OR REPLACE INTO links VALUES(?,?,?,?,?,?,?)',
                   (*child, *parent, source, label, time.time_ns()))
        return True

    def record_env_link(self, child_app, child_id, env_dict):
        if not isinstance(env_dict, dict):
            return False
        value = env_dict.get('TELEPLY_PARENT_CONVERSATION')
        pairs = [value.split(':', 1)] if isinstance(value, str) and ':' in value else []
        pairs.extend((app, env_dict.get(name)) for name, app in ENV_APPS.items())
        for app, tid in pairs:
            if app != child_app and isinstance(tid, str) and tid.strip():
                try:
                    return self.record_link(child_app, child_id, app, tid.strip(), 'hook_env')
                except ValueError:
                    continue
        return False

    def unlink(self, child_app, child_id):
        child = endpoint({'app': child_app, 'id': child_id})
        self.import_feed()
        with self.db() as db:
            db.execute('DELETE FROM links WHERE child_app=? AND child_id=?', child)
            db.execute('INSERT OR REPLACE INTO unlinked VALUES(?,?,?)', (*child, time.time_ns()))

    def import_feed(self):
        with self.feed_lock:
            try:
                f = self.feed.open('rb')
            except FileNotFoundError:
                return
            with f, self.db() as db:
                # Use the SQLite header's application-managed integer as the committed JSONL byte cursor.
                db.execute('BEGIN IMMEDIATE')
                offset = db.execute('PRAGMA user_version').fetchone()[0]
                size = f.seek(0, 2)
                if size == offset:
                    return
                f.seek(0 if size < offset else offset)
                offset = f.tell()
                for line in f:
                    if not line.endswith(b'\n'):
                        break
                    try:
                        row = json.loads(line)
                        child = relation_endpoint(row, 'child')
                        parent = relation_endpoint(row, 'parent')
                        self._record(db, *child, *parent,
                                     row.get('source', 'explicit'), row.get('label', ''))
                    except (KeyError, ValueError, TypeError):
                        pass
                    offset += len(line)
                db.execute(f'PRAGMA user_version={offset}')

    def all_links(self):
        self.import_feed()
        with self.db() as db:
            return {(r['child_app'], r['child_id']): dict(r) for r in db.execute('SELECT * FROM links ORDER BY created_at,rowid')}

    def build_tree(self, top_items, max_depth=2):
        nodes = {key(r): dict(r) for r in top_items}
        parents = {}
        components = {}

        def root(node):
            path = []
            while node in components:
                path.append(node)
                node = components[node]
            for member in path:
                components[member] = node
            return node

        for child, edge in self.all_links().items():
            parent = edge['parent_app'], edge['parent_id']
            if child not in nodes or parent not in nodes:
                continue
            ancestor = root(parent)
            if ancestor == child:
                continue
            components[child] = ancestor
            parents[child] = parent
            nodes[child].update(kind='delegated', parent=parent[1], parent_app=parent[0],
                                parent_title=nodes[parent].get('title', ''), readable=True,
                                delegation_source=edge['source'])
        for row in nodes.values():
            row['children'] = list(row.get('children', []))
        for child, parent in parents.items():
            nodes[parent]['children'].append(nodes[child])
        roots = []
        stack = [(r, roots, 0) for k, r in nodes.items() if k not in parents]
        while stack:
            original, siblings, depth = stack.pop()
            row = dict(original)
            siblings.append(row)
            row['children'] = []
            target = siblings if depth >= max_depth else row['children']
            for child in original.get('children', []):
                if child.get('kind') != 'delegated':
                    child = child | {'parent_title': original.get('title', '')}
                stack.append((child, target, depth + 1))
        for row in reversed(list(walk(roots))):
            kids = row['children']
            kids.sort(key=order)
            row['child_count'] = len(kids)
            row['child_running'] = sum(c['child_running'] + (c.get('status') in ('running', 'waiting')) for c in kids)
            if kids:
                row['updated'] = max(row.get('updated') or 0, kids[0]['updated'])
        return sorted(roots, key=order)

    def direct_children(self, items, app, tid):
        return next((r['children'] for r in walk(self.build_tree(items)) if key(r) == (app, tid)), [])

    def stats(self):
        links = self.all_links()
        with self.db() as db:
            return {'links': len(links), 'unlinked': db.execute('SELECT COUNT(*) FROM unlinked').fetchone()[0]}

    def schedule(self, catalog):
        if not self.scan_lock.acquire(blocking=False):
            return
        if time.monotonic() - self.last_scan < 15:
            self.scan_lock.release()
            return
        self.last_scan = time.monotonic()

        def scan():
            try:
                from agents import registry
                from agents.base import Unsupported
                def path_for(row):
                    if row['app'] == 'antigravity':
                        from agents.antigravity import _transcript_path
                        if re.fullmatch(r'[\w-]+', row['id']):
                            return _transcript_path(row['id'])
                        return None
                    return registry.get(row['app']).transcript_path(row)

                def read(row, limit):
                    try:
                        path = path_for(row)
                        if not path:
                            return b''
                        with Path(path).open('rb') as stream:
                            stream.seek(max(0, stream.seek(0, 2) - limit))
                            return stream.read(limit)
                    except (OSError, Unsupported):
                        return b''
                items = []
                oldest_activity = time.time() * 1000 - 86400000 - 300000
                for item in catalog():
                    if (item.get('updated') or 0) < oldest_activity:
                        continue
                    if not item.get('created') and not item.get('first_message_at'):
                        try:
                            path = path_for(item)
                            if path:
                                with Path(path).open('rb') as f:
                                    first = min((t for t in record_times(f.read(TAIL)) if t), default=0)
                                item = item | {'first_message_at': first}
                        except (Unsupported, OSError):
                            pass
                    items.append(item)
                self.infer_once(items, {row['app']: read for row in items}, enabled=True)
            except Exception:
                pass
            finally:
                self.scan_lock.release()
        threading.Thread(target=scan, name='delegation-infer', daemon=True).start()

    def infer_once(self, items, readers, enabled=False):
        if not enabled:
            return 0
        now = time.time() * 1000
        known = set(self.all_links())
        with self.db() as db:
            known.update(map(tuple, db.execute('SELECT child_app,child_id FROM unlinked')))
        cache = {}
        count = 0
        for child in items:
            created = child.get('created') or child.get('first_message_at') or 0
            tid = child['id']
            if key(child) in known or len(tid) < 16 or not 0 <= now - created <= 86400000:
                continue
            matches = []
            pattern = re.compile(r'(?<![\w-])' + re.escape(tid) + r'(?![\w-])')
            for parent in items:
                birth = parent.get('created') or parent.get('first_message_at')
                if (parent['app'] == child['app'] or not birth or birth > created + 60000
                        or parent['updated'] < created - 300000):
                    continue
                pk = key(parent)
                if pk not in cache:
                    reader = readers.get(parent['app'])
                    raw = reader(parent, TAIL) if reader else b''
                    raw = raw.encode() if isinstance(raw, str) else raw
                    cache[pk] = list(tool_records(raw[-TAIL:]))
                if any(abs((stamp or parent['updated']) - created) <= 300000 and pattern.search(record)
                       for stamp, record in cache[pk]):
                    matches.append(pk)
                    if len(matches) > 1:
                        break
            if len(matches) == 1:
                count += self.record_link(*key(child), *matches[0], source='inferred')
        return count


def timestamp(item):
    if not isinstance(item, dict):
        return 0
    value = item.get('timestamp') or item.get('time') or item.get('created_at')
    if isinstance(value, (float, int)):
        return value * 1000 if value < 100000000000 else value
    if isinstance(value, str):
        try:
            value = re.sub(r'(\.\d{6})\d+', r'\1', value)
            return datetime.fromisoformat(value.replace('Z', '+00:00')).timestamp() * 1000
        except (ValueError, OSError, OverflowError):
            pass
    return 0


def record_times(raw):
    for line in raw.splitlines():
        try:
            value = json.loads(line)
        except (ValueError, UnicodeError):
            continue
        yield timestamp(value)


def tool_records(raw):
    types = {'GENERIC', 'tool_call', 'tool_result', 'tool_use', 'function_call', 'function_call_output',
             'custom_tool_call', 'custom_tool_call_output'}
    for line in raw.splitlines():
        try:
            value = json.loads(line)
        except (ValueError, UnicodeError):
            continue
        stamp = timestamp(value)
        stack = [value]
        while stack:
            item = stack.pop()
            if isinstance(item, list):
                stack.extend(item)
            elif isinstance(item, dict):
                if (isinstance(item.get('type'), str) and item['type'] in types) or item.get('role') == 'tool':
                    yield stamp, json.dumps(item, ensure_ascii=False)
                else:
                    if isinstance(item.get('tool_calls'), list):
                        yield stamp, json.dumps(item['tool_calls'], ensure_ascii=False)
                    stack.extend(item[k] for k in ('message', 'content', 'payload') if k in item)
