"""Cross-assistant conversation relationships."""
from contextlib import contextmanager
from datetime import datetime
import json
import re
import secrets
import shutil
import sqlite3
import threading
import time
from pathlib import Path

import app_paths

PRIORITY = {'explicit': 3, 'teleply_new': 3, 'manual': 3, 'side_chat': 3, 'fork': 3, 'hook_env': 2, 'inferred': 1}
LEDGER_SOURCES = frozenset({'explicit', 'teleply_new', 'hook_env', 'inferred'})
DOCK_SOURCES = frozenset({'manual', 'side_chat'})
KEEP_OVER_LEDGER = frozenset({'manual', 'side_chat', 'fork'})
TREE_KIND = {'side_chat': 'side_chat', 'fork': 'fork', 'manual': 'manual'}
SCHEMA_VERSION = '2'
ENV_APPS = {'ANTIGRAVITY_CONVERSATION_ID': 'antigravity', 'DSH_SESSION_ID': 'deepseek',
            'CLAUDE_SESSION_ID': 'claude', 'CODEX_THREAD_ID': 'codex'}
TAIL = 128 * 1024


class CycleError(ValueError):
    pass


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
    def __init__(self, path=None, layout_path=None):
        self.path = Path(path or app_paths.DATA / 'delegations.sqlite')
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.layout_path = Path(layout_path or self.path.with_name('console-layout.json'))
        self.log_path = self.path.with_name('relations-migrate.log')
        self.migration_error = ''
        self.write_lock = threading.Lock()
        self.feed = self.path.with_name('delegation-links.jsonl')
        self.feed_lock = threading.Lock()
        self.scan_lock = threading.Lock()
        self.last_scan = float('-inf')
        with self.db() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS links(child_app TEXT,child_id TEXT,parent_app TEXT,parent_id TEXT,
                    source TEXT,label TEXT,created_at INTEGER,PRIMARY KEY(child_app,child_id));
                CREATE TABLE IF NOT EXISTS unlinked(child_app TEXT,child_id TEXT,at INTEGER,PRIMARY KEY(child_app,child_id));
                CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE IF NOT EXISTS relations(
                    rid TEXT PRIMARY KEY, kind TEXT NOT NULL,
                    from_app TEXT NOT NULL, from_id TEXT NOT NULL, to_app TEXT NOT NULL, to_id TEXT NOT NULL,
                    source TEXT NOT NULL, label TEXT NOT NULL DEFAULT '',
                    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, meta TEXT,
                    UNIQUE(kind, from_app, from_id, to_app, to_id));
                CREATE UNIQUE INDEX IF NOT EXISTS one_parent ON relations(to_app,to_id) WHERE kind='child';
                CREATE INDEX IF NOT EXISTS relations_from ON relations(from_app,from_id,kind);
            """)
        self.migrate()
        with self.db() as db:
            self._revision = int(self._value(db, 'revision'))

    @contextmanager
    def db(self):
        db = sqlite3.connect(self.path)
        db.row_factory = sqlite3.Row
        try:
            with db:
                yield db
        finally:
            db.close()

    @staticmethod
    def _value(db, key):
        row = db.execute('SELECT value FROM meta WHERE key=?', (key,)).fetchone()
        return row[0] if row else '0'

    def _log(self, message):
        with self.log_path.open('a', encoding='utf-8') as out:
            print(datetime.now().strftime('%Y-%m-%d %H:%M:%S'), message, file=out)

    @staticmethod
    def _backup_path(path):
        now = datetime.now()
        target = path.with_name(path.name + now.strftime('.bak-%Y%m%d'))
        if target.exists():
            target = target.with_name(target.name + now.strftime('-%H%M%S'))
            while target.exists():
                target = target.with_name(target.name + '-1')
        return target

    def migrate(self):
        try:
            with self.db() as db:
                db.execute('BEGIN IMMEDIATE')
                if self._value(db, 'schema_version') == SCHEMA_VERSION:
                    return
                if self.layout_path.exists() or db.execute('SELECT 1 FROM links LIMIT 1').fetchone():
                    target = sqlite3.connect(self._backup_path(self.path))
                    try:
                        with self.db() as reader:
                            reader.backup(target)
                    finally:
                        target.close()
                    if self.layout_path.exists():
                        shutil.copy2(self.layout_path, self._backup_path(self.layout_path))
                db.execute("INSERT OR IGNORE INTO meta VALUES('feed_offset', ?)",
                           (str(db.execute('PRAGMA user_version').fetchone()[0]),))
                for row in db.execute('SELECT * FROM links ORDER BY created_at,rowid'):
                    child = row['child_app'], row['child_id']
                    if self._parent(db, child):
                        continue
                    stamp = row['created_at']
                    self._insert(db, (row['parent_app'], row['parent_id']), child,
                                 row['source'] if row['source'] in PRIORITY else 'explicit',
                                 row['label'] or '', stamp // 1000000 if stamp > 10**14 else stamp)
                try:
                    layout = json.loads(self.layout_path.read_text(encoding='utf-8-sig'))
                except (OSError, ValueError):
                    layout = {}
                docks = layout.get('docked') if isinstance(layout, dict) else None
                for ck, pk in docks.items() if isinstance(docks, dict) else ():
                    try:
                        child, parent = [endpoint(dict(zip(('app', 'id'), k.split(':', 1))))
                                         for k in (ck, pk) if isinstance(k, str)]
                    except ValueError:
                        self._log('迁移：跳过无效挂靠标识')
                        continue
                    if parent == child:
                        self._log(f'迁移：{ck} → {pk}：不能形成循环挂靠')
                        continue
                    old = self._parent(db, child)
                    if old and (old['from_app'], old['from_id']) == parent:
                        if old['source'] not in DOCK_SOURCES:
                            db.execute("UPDATE relations SET source='manual', updated_at=? WHERE rid=?",
                                       (int(time.time() * 1000), old['rid']))
                            self._log(f"迁移：{ck} 已在 {pk} 下（{old['source']}），改记 manual")
                        continue
                    try:
                        self._record(db, parent, child, 'manual', '', True)
                    except ValueError as exc:
                        self._log(f'迁移：{ck} → {pk}：{exc}')
                        continue
                    if old:
                        self._log(f"迁移：{ck} 原来挂在 {old['from_app']}:{old['from_id']}（{old['source']}），按中控台改挂到 {pk}")
                db.execute("INSERT OR REPLACE INTO meta VALUES('schema_version', ?)", (SCHEMA_VERSION,))
                db.execute("INSERT OR IGNORE INTO meta VALUES('revision','1')")
        except Exception as exc:
            self.migration_error = f'{type(exc).__name__}: {exc}'
            try:
                self._log(self.migration_error)
            except OSError:
                pass

    @contextmanager
    def _write(self):
        with self.write_lock:
            with self.db() as db:
                db.execute('BEGIN IMMEDIATE')
                yield db
                rev = int(self._value(db, 'revision'))
            self._revision = rev

    @staticmethod
    def _bump(db):
        db.execute("INSERT INTO meta VALUES('revision','1') ON CONFLICT(key) DO UPDATE SET value=value+1")

    @staticmethod
    def _parent(db, child):
        return db.execute("SELECT * FROM relations WHERE kind='child' AND to_app=? AND to_id=?", child).fetchone()

    @staticmethod
    def _insert(db, parent, child, source, label, stamp, meta=None):
        rid = 'rel_' + secrets.token_hex(6)
        db.execute("INSERT INTO relations VALUES(?,'child',?,?,?,?,?,?,?,?,?)",
                   (rid, *parent, *child, source, label, stamp, stamp, meta))
        return rid

    @staticmethod
    def _validate(parent, child, source, label):
        parent, child = [endpoint({'app': app, 'id': tid}) for app, tid in (parent, child)]
        if not isinstance(source, str) or source not in PRIORITY:
            raise ValueError('关系来源无效')
        if not isinstance(label, str):
            raise ValueError('关系标签无效')
        if parent == child:
            raise CycleError('不能挂到它自己下面')
        return parent, child

    def link(self, parent, child, source, label='', replace=False, meta=None) -> dict:
        parent, child = self._validate(parent, child, source, label)
        if source == 'inferred' and child[0] == parent[0]:
            return dict(rid=None, changed=False, conflict=None)
        self.import_feed()
        with self._write() as db:
            result = self._record(db, parent, child, source, label, replace, meta)
            if result['changed']:
                self._bump(db)
            return result

    def _record(self, db, parent, child, source, label, replace, meta=None):
        result = dict(rid=None, changed=False, conflict=None)
        if source == 'inferred' and child[0] == parent[0]:
            return result
        if PRIORITY[source] < 3 and db.execute('SELECT 1 FROM unlinked WHERE child_app=? AND child_id=?', child).fetchone():
            return result
        old = self._parent(db, child)
        stamp = int(time.time() * 1000)
        if old:
            same_parent = (old['from_app'], old['from_id']) == parent
            if source in LEDGER_SOURCES and old['source'] in KEEP_OVER_LEDGER:
                if same_parent:
                    return result | {'rid': old['rid']}
                return result | {'conflict': dict(old)}
            if same_parent:
                result['rid'] = old['rid']
                if (source != 'inferred' and PRIORITY[source] >= PRIORITY[old['source']]
                        and (source, label) != (old['source'], old['label'])):
                    db.execute('UPDATE relations SET source=?,label=?,updated_at=? WHERE rid=?',
                               (source, label, stamp, old['rid']))
                    result['changed'] = True
                return result
            if source == 'inferred' or PRIORITY[source] < PRIORITY[old['source']] or replace is not True:
                return result | {'conflict': dict(old)}
        ancestor = parent
        for _ in range(64):
            edge = self._parent(db, ancestor)
            if not edge:
                break
            ancestor = edge['from_app'], edge['from_id']
            if ancestor == child:
                raise CycleError('不能形成循环挂靠')
        payload = json.dumps(meta, ensure_ascii=False) if isinstance(meta, dict) else None
        if old:
            db.execute('DELETE FROM relations WHERE rid=?', (old['rid'],))
        db.execute('DELETE FROM unlinked WHERE child_app=? AND child_id=?', child)
        return result | {'changed': True, 'rid': self._insert(db, parent, child, source, label, stamp, payload)}

    def record_link(self, child_app, child_id, parent_app, parent_id, source='explicit', label=''):
        try:
            return self.link((parent_app, parent_id), (child_app, child_id), source, label, replace=True)['changed']
        except CycleError:
            return False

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

    @staticmethod
    def _mark_unlinked(db, child):
        return db.execute('INSERT OR IGNORE INTO unlinked VALUES(?,?,?)',
                          (*child, int(time.time() * 1000))).rowcount

    def unlink(self, child_app, child_id) -> bool:
        child = endpoint({'app': child_app, 'id': child_id})
        self.import_feed()
        with self._write() as db:
            removed = db.execute("DELETE FROM relations WHERE kind='child' AND to_app=? AND to_id=?", child).rowcount
            if self._mark_unlinked(db, child) or removed:
                self._bump(db)
            return bool(removed)

    def _remove(self, db, row):
        db.execute('DELETE FROM relations WHERE rid=?', (row['rid'],))
        if row['kind'] == 'child':
            self._mark_unlinked(db, (row['to_app'], row['to_id']))
        self._bump(db)

    def unlink_rid(self, rid) -> dict | None:
        with self._write() as db:
            row = db.execute('SELECT * FROM relations WHERE rid=?', (rid,)).fetchone()
            if row:
                self._remove(db, row)
                return dict(row)
            return None

    def unlink_dock(self, child_app, child_id) -> bool:
        with self._write() as db:
            row = self._parent(db, (child_app, child_id))
            if row and row['source'] in DOCK_SOURCES:
                self._remove(db, row)
                return True
            return False

    def record_relay(self, src, dst, chain_id, hid) -> str:
        src, dst = [endpoint(dict(app=a, id=i)) for a, i in (src, dst)]
        if src == dst:
            raise ValueError('不能接力给它自己')
        stamp = int(time.time() * 1000)
        meta = json.dumps(dict(chain_id=chain_id, hid=hid), ensure_ascii=False)
        with self._write() as db:
            row = db.execute("INSERT INTO relations VALUES(?,'relay',?,?,?,?,'relay','',?,?,?) "
                             "ON CONFLICT(kind,from_app,from_id,to_app,to_id) DO UPDATE SET "
                             "updated_at=excluded.updated_at, meta=excluded.meta RETURNING rid",
                             ('rel_' + secrets.token_hex(6), *src, *dst, stamp, stamp, meta)).fetchone()
            self._bump(db)
            return row[0]

    def relay_edges(self, app, tid) -> list[dict]:
        with self.db() as db:
            rows = db.execute("SELECT * FROM relations WHERE kind='relay' AND "
                              "((from_app=? AND from_id=?) OR (to_app=? AND to_id=?)) "
                              "ORDER BY updated_at,rid", (app, tid, app, tid))
            return [dict(row) | dict(meta=json.loads(row['meta'])) for row in rows]

    def relay_chains(self, limit=300) -> list[dict]:
        chains = {}
        with self.db() as db:
            rows = db.execute("SELECT from_app,from_id,to_app,to_id,created_at,updated_at,rid,meta "
                              "FROM relations WHERE kind='relay' ORDER BY created_at,rid")
            for row in rows:
                try:
                    meta = json.loads(row['meta'])
                except (ValueError, TypeError):
                    continue
                chain_id = meta.get('chain_id') if isinstance(meta, dict) else None
                if not isinstance(chain_id, str) or not chain_id.strip():
                    continue
                src = f"{row['from_app']}:{row['from_id']}"
                dst = f"{row['to_app']}:{row['to_id']}"
                at = row['updated_at']
                chain = chains.setdefault(chain_id, dict(chain_id=chain_id, keys={}, latest=dst, at=at))
                chain['keys'].update(dict.fromkeys((src, dst)))
                if at >= chain['at']:
                    chain.update(latest=dst, at=at)
        ordered = sorted(chains.values(), key=lambda ch: (-ch['at'], ch['chain_id']))
        return [ch | dict(keys=list(ch['keys'])) for ch in ordered[:max(0, limit)]]

    def touch_reference(self, src, target, source) -> None:
        src, target = [endpoint({'app': app, 'id': tid}) for app, tid in (src, target)]
        if source not in ('chat', 'quote', 'handback'):
            raise ValueError('引用来源无效')
        if src == target:
            return
        stamp = int(time.time() * 1000)
        with self._write() as db:
            db.execute("INSERT INTO relations VALUES(?,'reference',?,?,?,?,?,'',?,?,NULL) "
                       "ON CONFLICT(kind,from_app,from_id,to_app,to_id) DO UPDATE SET "
                       "updated_at=excluded.updated_at, source=excluded.source",
                       ('rel_' + secrets.token_hex(6), *src, *target, source, stamp, stamp))

    def references_from(self, app, tid, limit=50) -> list[dict]:
        with self.db() as db:
            return list(map(dict, db.execute("SELECT to_app,to_id,source,updated_at FROM relations "
                            "WHERE kind='reference' AND from_app=? AND from_id=? ORDER BY updated_at DESC LIMIT ?",
                            (app, tid, limit))))

    def child_snapshot(self, app, tid) -> dict:
        child = endpoint(dict(app=app, id=tid))
        with self.db() as db:
            db.execute("BEGIN")
            edge = self._parent(db, child)
            row = db.execute("SELECT at FROM unlinked WHERE child_app=? AND child_id=?", child).fetchone()
            return {'edge': dict(edge) if edge else None, 'unlinked_at': row[0] if row else None}

    def restore_child(self, app, tid, snap) -> None:
        child = endpoint(dict(app=app, id=tid))
        with self._write() as db:
            db.execute("DELETE FROM relations WHERE kind='child' AND to_app=? AND to_id=?", child)
            if snap['edge']:
                db.execute("INSERT INTO relations VALUES(:rid,:kind,:from_app,:from_id,:to_app,:to_id,"
                           ":source,:label,:created_at,:updated_at,:meta)", snap['edge'])
            db.execute("DELETE FROM unlinked WHERE child_app=? AND child_id=?", child)
            if snap['unlinked_at'] is not None:
                db.execute("INSERT INTO unlinked VALUES(?,?,?)", (*child, snap['unlinked_at']))
            self._bump(db)

    def parent_edge(self, app, tid) -> dict | None:
        with self.db() as db:
            row = self._parent(db, (app, tid))
            return dict(row) if row else None

    def child_edges(self, app, tid) -> list[dict]:
        with self.db() as db:
            return list(map(dict, db.execute("SELECT * FROM relations WHERE kind='child' AND from_app=? "
                                             "AND from_id=? ORDER BY created_at,rid", (app, tid))))

    def docked_map(self) -> dict[str, str]:
        with self.db() as db:
            return {f'{a}:{i}': f'{b}:{j}' for a, i, b, j in db.execute(
                "SELECT to_app,to_id,from_app,from_id FROM relations WHERE kind='child' AND source IN (?,?)",
                tuple(DOCK_SOURCES))}

    def revision(self) -> int:
        return self._revision

    def import_feed(self):
        with self.feed_lock:
            try:
                f = self.feed.open('rb')
            except FileNotFoundError:
                return
            with f, self._write() as db:
                offset = int(self._value(db, 'feed_offset'))
                changed = False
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
                        source, label = row.get('source', 'explicit'), row.get('label', '')
                        self._validate(parent, child, source, label)
                        result = self._record(db, parent, child, source, label, True)
                        changed |= result['changed']
                    except (KeyError, ValueError, TypeError):
                        pass
                    offset += len(line)
                db.execute("INSERT OR REPLACE INTO meta VALUES('feed_offset',?)", (str(offset),))
                if changed:
                    self._bump(db)

    def all_links(self):
        self.import_feed()
        with self.db() as db:
            return {(r['child_app'], r['child_id']): dict(r) for r in db.execute(
                "SELECT to_app child_app,to_id child_id,from_app parent_app,from_id parent_id,source,label,created_at "
                "FROM relations WHERE kind='child' ORDER BY created_at,rid")}

    def build_tree(self, top_items, max_depth=2, sources=None):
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
            if sources is not None and edge['source'] not in sources:
                continue
            parent = edge['parent_app'], edge['parent_id']
            if child not in nodes or parent not in nodes:
                continue
            ancestor = root(parent)
            if ancestor == child:
                continue
            components[child] = ancestor
            parents[child] = parent
            nodes[child].update(kind=TREE_KIND.get(edge['source'], 'delegated'), parent=parent[1], parent_app=parent[0],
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
                if child.get('delegation_source') is None:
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
