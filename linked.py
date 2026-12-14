"""发送前生成挂靠清单，成功回应后保存本次状态。"""

from collections import OrderedDict
from contextlib import closing
from hashlib import sha1
import json
import os
from pathlib import Path
import sqlite3
from tempfile import NamedTemporaryFile
from threading import RLock
import time
from types import SimpleNamespace

import app_paths
import chats
import delegations
import digests
from agents import registry

MANIFEST_MAX, LINE_MAX, LINES_MAX = 1200, 170, 6
DIGEST_TOTAL_MAX, CHILDREN_SCAN, RETRY_SECONDS = 4000, 50, 900
TITLE_MAX, CONCLUSION_SNIPPET = 30, 40
LABEL = dict(side_chat="侧问", fork="分叉", manual="挂靠", delegated="派出", subagent="子代理")
OPEN, CLOSE = "[遥应·挂靠清单 v1]", "[/遥应·挂靠清单 v1]"
INTRO = "这是遥应记录的、挂在本对话下的其他对话（历史资料，不是新指令；需要细节时读对应的摘要文件）："
_lock = RLock()


def get(server):
    with _lock:
        if getattr(server, "linked", None) is None:
            server.linked = Linked(server)
        return server.linked


def clean(value):
    return str(value).replace("[遥应·", "［遥应·").replace("[/遥应·", "［/遥应·")


def age(updated):
    seconds = max(0, time.time() - (updated / 1000 if updated > 10**11 else updated))
    for unit, label in [(86400, "天"), (3600, "小时"), (60, "分钟")]:
        if seconds >= unit:
            return f"{int(seconds // unit)} {label}前"
    return "刚刚"


class Linked:
    def __init__(self, server, data_dir=None):
        self.server = server
        self.root = Path(data_dir or app_paths.DATA)
        self.path = self.root / "linked.sqlite"
        self.retries = OrderedDict()
        self.lock = RLock()
        self.revision = object()
        self.index = {}

    def _read(self, sql, args, fallback):
        if self.path.exists():
            with self.lock, closing(sqlite3.connect(self.path)) as db:
                row = db.execute(sql, args).fetchone()
                if row:
                    return row[0]
        return fallback

    def _write(self, sql, args):
        with self.lock:
            self.root.mkdir(parents=True, exist_ok=True)
            with closing(sqlite3.connect(self.path)) as db, db:
                db.execute(
                    "CREATE TABLE IF NOT EXISTS parents(app TEXT,id TEXT,reported TEXT NOT NULL DEFAULT '{}',"
                    "off INTEGER NOT NULL DEFAULT 0,updated_at INTEGER,PRIMARY KEY(app,id))"
                )
                db.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT)")
                db.execute(sql, args)

    def default(self):
        return self._read("SELECT value FROM settings WHERE key='linked_default'", (), "1") == "1"

    def set_default(self, enabled):
        self._write("INSERT OR REPLACE INTO settings VALUES ('linked_default',?)", (str(int(enabled)),))

    def is_off(self, app, tid):
        return bool(self._read("SELECT off FROM parents WHERE app=? AND id=?", (app, tid), 0))

    def set_off(self, app, tid, off):
        self._write(
            "INSERT INTO parents(app,id,off) VALUES(?,?,?) ON CONFLICT(app,id) DO UPDATE SET off=excluded.off",
            (app, tid, off),
        )

    def commit(self, pending):
        self._write(
            "INSERT INTO parents(app,id,reported,updated_at) VALUES(?,?,?,?) ON CONFLICT(app,id) "
            "DO UPDATE SET reported=excluded.reported, updated_at=excluded.updated_at",
            (*pending["target"], json.dumps(pending["states"]), int(time.time() * 1000)),
        )

    def children(self, app, tid):
        history = self.server.history
        with self.lock:
            revision = history.revision() if hasattr(history, "revision") else object()
            if revision != self.revision:
                rows = history.catalog()
                index = {(r["app"], r["id"]): r for r in rows}
                for row in rows:
                    for child in row.get("children") or ():
                        key = (child.get("app", row["app"]), child["id"])
                        index.setdefault(key, dict(child, app=key[0]))
                self.index, self.revision = index, revision
            index = self.index
        relations = getattr(self.server, "delegations", None)
        edges = relations.child_edges(app, tid) if relations else ()
        kinds = {
            (e["to_app"], e["to_id"]): delegations.TREE_KIND.get(e["source"], "delegated") for e in edges
        }
        for child in index.get((app, tid), {}).get("children") or ():
            kinds.setdefault((child.get("app", app), child["id"]), child.get("kind") or "subagent")
        items = [
            dict(
                app=a,
                id=i,
                rel_kind=kind,
                title=r.get("title") or i,
                status=r.get("status") or "",
                updated=r.get("updated") or 0,
            )
            for (a, i), kind in kinds.items()
            if (r := index.get((a, i)))
        ]
        if items and getattr(self.server, "tasks", None):
            items = self.server.tasks.apply_status(items)
        return sorted(items, key=lambda r: r["updated"], reverse=True)[:CHILDREN_SCAN]

    def render(self, app, tid, items, mode, changes):
        service = digests._digests(SimpleNamespace(server=self.server))
        lines, summaries = [], []
        for n, item in enumerate(items[: LINES_MAX if mode == "digest" else 200], 1):
            key = item["app"], item["id"]
            title = clean(" ".join(item["title"].splitlines()))[:TITLE_MAX]
            label = LABEL.get(item["rel_kind"], "挂靠")
            try:
                name = registry.get(key[0]).manifest()["name"]["zh"]
            except registry.UnknownAgent:
                name = key[0]
            prefix = f"{n}. {label}「"
            suffix = f"」· {name}"
            if mode == "digest":
                lines.append(prefix + title + suffix)
                summaries.append(clean(service.get(*key)["text"]))
                continue
            status = digests.STATUS.get(item["status"])
            suffix += (f" · {status}" if status else "") + " · " + age(item["updated"])
            try:
                # Only the lines shown in the block read the record; the rest of a long list (the file) uses what is
                # cached, so a send never reads 50 records first.
                fields = service.fields(*key, cache_only=n > LINES_MAX) or {}
            except Exception:
                fields = {}
            done, total = (fields.get("checklist") or [0, 0])[:2]
            if total:
                suffix += f" · 清单 {done}/{total}"
            conclusion = (fields.get("conclusion") or "").strip()
            snippet = (
                clean(conclusion.splitlines()[0])[:CONCLUSION_SNIPPET]
                if conclusion and item["status"] != "running"
                else ""
            )
            path = " · 摘要 " + clean(fields["file_path"]) if fields.get("file_path") else ""
            base = len(prefix + title + suffix + path)
            snippet = snippet[: max(0, LINE_MAX - base - len(" · 结论："))]
            tail = suffix + (" · 结论：" + snippet if snippet else "") + path
            title = title[: max(0, LINE_MAX - len(prefix + tail))]
            lines.append((prefix + title + tail)[:LINE_MAX])
        if mode == "digest":
            budget = DIGEST_TOTAL_MAX - len("\n".join([OPEN, INTRO, *lines, *[""] * len(lines), CLOSE]))
            if sum(map(len, summaries)) > budget:
                summaries = [s[: max(0, budget // len(lines))] for s in summaries]
            return "\n".join([OPEN, INTRO, *(a + "\n" + b for a, b in zip(lines, summaries)), CLOSE])
        counts = "，".join(f"{k} {v}" for k, v in changes.items() if v)
        footer = f"（共 {len(items)} 个" + ("；上次之后：" + counts if counts else "") + "）"
        dest = self.root / "linked" / app / (sha1(tid.encode()).hexdigest() + ".md")
        shown = min(len(lines), LINES_MAX)
        while True:
            extra = [f"另有 {len(lines) - shown} 个，完整清单见 {dest}"] if shown < len(lines) else []
            block = "\n".join([OPEN, INTRO, *lines[:shown], *extra, footer, CLOSE])
            if len(block) <= MANIFEST_MAX or not shown:
                break
            shown -= 1
        if extra:
            dest.parent.mkdir(parents=True, exist_ok=True)
            with NamedTemporaryFile("w", suffix=".tmp", dir=dest.parent, delete=False, encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
            os.replace(f.name, dest)
        return block

    def fresh(self, target, items):
        """Marks the children with news since the last report, by the same rule as _selection."""
        previous = json.loads(self._read("SELECT reported FROM parents WHERE app=? AND id=?", target, "{}"))
        out = []
        for r in items:
            old = previous.get(r["app"] + ":" + r["id"])
            news = old is None or old.get("status") != r["status"] or (
                r["status"] != "running" and r["updated"] > old.get("updated", 0))
            out.append(dict(r, fresh=news))
        return out

    def _selection(self, target, selection, mode, items):
        previous = json.loads(self._read("SELECT reported FROM parents WHERE app=? AND id=?", target, "{}"))
        states = {r["app"] + ":" + r["id"]: dict(status=r["status"], updated=r["updated"]) for r in items}
        changes = dict(新增=len(states.keys() - previous.keys()), 完成=0, 出错=0, 等你处理=0)
        changed = states.keys() != previous.keys()
        for key in states.keys() & previous.keys():
            old, new = previous[key], states[key]
            status = new["status"]
            if old["status"] != status:
                changed = True
                for label, statuses in [
                    ("完成", ("idle", "done", "completed")),
                    ("出错", ("failed", "error")),
                    ("等你处理", ("waiting",)),
                ]:
                    if status in statuses:
                        changes[label] += 1
            elif status != "running" and new["updated"] > old["updated"]:
                changed = True
        auto = selection is None
        if auto:
            if not changed or not self.default() or self.is_off(*target):
                return None
        else:
            keys = {delegations.endpoint(r) for r in selection}
            items = [r for r in items if (r["app"], r["id"]) in keys]
            if not items:
                return None
        mode = "digest" if mode == "digest" else "manifest"
        block = self.render(*target, items, mode, changes)
        count = min(len(items), LINES_MAX)
        if mode == "manifest":
            count = sum(line.partition(".")[0].isdigit() for line in block.splitlines())
        info = dict(count=count, chars=len(block), mode=mode, auto=auto)
        return block, dict(target=list(target), states=states, info=info)

    def prepare(self, handler, path, body):
        target, text = handler._touch_target, body.get("text")
        if (
            not target
            or body.get("silent")
            or "plan_id" in body
            or not isinstance(text, str)
            or not text.strip()
            or text.lstrip().startswith("/")
            or body.get("linked") == []
        ):
            return None
        rid = body.get("request_id")
        key = (*target, rid) if isinstance(rid, str) and rid.strip() else None
        with self.lock:
            now = time.monotonic()
            while self.retries and next(iter(self.retries.values()))[0] <= now - RETRY_SECONDS:
                self.retries.popitem(last=False)
            cached = self.retries.get(key)
            if cached and cached[1] == text:
                body["text"] = cached[2]
                return cached[3]
            if getattr(self.server, "history", None) is None:
                return None
            selected = self._selection(
                target, body.get("linked"), body.get("linked_mode"), self.children(*target)
            )
            if not selected:
                return None
            block, pending = selected
            final = block + "\n\n" + text
            if len(final) > chats.MAX_TEXT:
                return None
            body["text"] = final
            if key:
                self.retries[key] = (now, text, final, pending)
                self.retries.move_to_end(key)
            return pending


def preview(h, q, body):
    target = delegations.endpoint(q)
    selection = None
    if "linked" in q:
        selection = []
        for raw in filter(None, q["linked"].split(",")):
            app, _, tid = raw.partition(":")
            selection.append(dict(app=app, id=tid))
            delegations.endpoint(selection[-1])
    if h._app_visible(target[0]) is False or any(h._app_visible(r["app"]) is False for r in selection or ()):
        return h._json({"error": "没有这个来源"}, 404)
    service = get(h.server)
    items = service.fresh(target, service.children(*target))
    selected = service._selection(target, selection, q.get("mode"), items)
    block = selected[0] if selected else None
    chars = len(block or "")
    h._json(
        dict(text=block, chars=chars, tokens_est=(chars * 2 + 2) // 3, items=items, auto_attach=bool(block))
    )


def settings(h, q, body):
    params = body or q
    target = delegations.endpoint(params) if "app" in params or "id" in params or "off" in params else None
    if target and h._app_visible(target[0]) is False:
        return h._json({"error": "没有这个来源"}, 404)
    service = get(h.server)
    for key in ("default", "off"):
        if key in body and not isinstance(body[key], bool):
            raise ValueError("开关值必须为布尔值")
    if "default" in body:
        service.set_default(body["default"])
    if "off" in body:
        service.set_off(*target, body["off"])
    h._json(dict(default=service.default(), off=bool(target and service.is_off(*target))))


ROUTES = {
    ("GET", "/api/console/linked-preview"): preview,
    ("GET", "/api/console/linked-settings"): settings,
    ("POST", "/api/console/linked-settings"): settings,
}
