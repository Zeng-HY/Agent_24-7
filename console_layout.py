"""Local persistent sidebar layout store for Teleply PC Central Console (Phase 3).

Stores user-defined custom conversation groups (自定义挂靠组), cross-agent & same-agent
hierarchical conversation docking (层级挂靠), pinned conversation ordering, and project
group ordering in Teleply's own data folder (`DATA / 'console-layout.json'`).

Never modifies or moves any vendor conversation files on disk (`~/.codex`, `~/.claude`,
DeepSeek Harness DB, or Antigravity DB).
"""
from __future__ import annotations

import copy
from collections import OrderedDict
from itertools import chain
import json
import os
import re
from types import SimpleNamespace
import secrets
import stat
import subprocess
import threading
import time
import zlib
from pathlib import Path
from typing import Any
from urllib.parse import unquote, urlsplit

import app_paths

KEY_RE = re.compile(r"^[a-z][a-z0-9_-]{0,63}:[^\s]{1,256}$")
GROUP_ID_RE = re.compile(r"^grp_[a-z0-9_-]{2,48}$")
ALLOWED_COLORS = {"slate", "blue", "green", "amber", "coral", "purple"}
ALLOWED_SORTS = {"manual", "updated"}
MAX_GROUPS = 100
MAX_ITEMS_PER_GROUP = 500
MAX_PINNED = 200
MAX_DOCKED = 1000
MAX_PROJECTS = 300
MAX_CHAINS = 300
UNDO_SECONDS = 10
UNDO_KEEP = 20
STRUCTURE = ('pinned', 'pinned_sort', 'pinned_collapsed', 'groups', 'docked', 'project_order')


def clean_group_folder(raw: Any) -> str:
    text = str(raw or "").strip()
    if len(text) >= 2 and text.startswith('"') and text.endswith('"'):
        text = text[1:-1].strip()
    if not text:
        return ""
    if len(text) > 512:
        raise ValueError("文件夹路径太长（最多 512 字）")
    path = Path(text)
    if not path.is_absolute():
        raise ValueError(r"请填完整的文件夹路径，例如 D:\Projects\demo")
    try:
        exists = path.is_dir()
    except OSError:
        exists = False
    if not exists:
        raise ValueError("这台电脑上没有这个文件夹：" + text)
    return os.path.normpath(text)


def valid_conv_key(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("对话标识无效")
    s = value.strip()
    if not KEY_RE.fullmatch(s):
        raise ValueError("对话标识格式无效")
    return s


def _clean_meta(raw: Any) -> dict[str, str] | None:
    if not isinstance(raw, dict):
        return None
    app = str(raw.get("app") or "").strip()
    cid = str(raw.get("id") or "").strip()
    if not app or not cid:
        return None
    out: dict[str, str] = {
        "app": app[:64],
        "id": cid[:256],
        "title": str(raw.get("title") or "新对话").strip()[:240] or "新对话",
    }
    folder = str(raw.get("folder") or "").strip()[:160]
    cwd = str(raw.get("cwd") or "").strip()[:512]
    if folder:
        out["folder"] = folder
    if cwd:
        out["cwd"] = cwd
    return out


def _dedupe_keys(items: Any, limit: int) -> list[str]:
    if not isinstance(items, list):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for item in items:
        if not isinstance(item, str):
            continue
        s = item.strip()
        if not KEY_RE.fullmatch(s) or s in seen:
            continue
        seen.add(s)
        out.append(s)
        if len(out) >= limit:
            break
    return out


class ConsoleLayoutStore:
    def __init__(self, path: Path | str | None = None, relations=None):
        self.relations = relations
        self.path = Path(path or (app_paths.DATA / "console-layout.json"))
        self.lock = threading.RLock()
        self._revision = None
        self._undo = OrderedDict()
        self._snaps = None

    def _default(self) -> dict[str, Any]:
        return {
            "version": 1,
            "updated_at": 0,
            "pinned": [],
            "pinned_sort": "manual",
            "pinned_collapsed": False,
            "groups": [],
            "docked": {},
            "chains": [],
            "project_order": [],
            "meta_cache": {},
        }

    def _normalize(self, raw: Any) -> dict[str, Any]:
        base = self._default()
        if not isinstance(raw, dict):
            return base

        base["updated_at"] = int(raw.get("updated_at") or 0)
        base["pinned_sort"] = raw.get("pinned_sort") if raw.get("pinned_sort") in ALLOWED_SORTS else "manual"
        base["pinned_collapsed"] = bool(raw.get("pinned_collapsed") is True)

        # 1) Normalize docked map (child -> parent), breaking self-links and cycles
        raw_docked = self.relations.docked_map() if self.relations is not None else raw.get("docked")
        docked: dict[str, str] = {}
        if isinstance(raw_docked, dict):
            for ck, pk in raw_docked.items():
                if len(docked) >= MAX_DOCKED:
                    break
                if not (isinstance(ck, str) and isinstance(pk, str)):
                    continue
                ck_s, pk_s = ck.strip(), pk.strip()
                if not (KEY_RE.fullmatch(ck_s) and KEY_RE.fullmatch(pk_s)) or ck_s == pk_s:
                    continue
                docked[ck_s] = pk_s
        # Remove any cycle in docked
        safe_docked: dict[str, str] = {}
        for ck, pk in docked.items():
            visited = {ck}
            cur: str | None = pk
            depth = 0
            cyclic = False
            while cur is not None:
                if cur in visited or depth > 6:
                    cyclic = True
                    break
                visited.add(cur)
                cur = docked.get(cur)
                depth += 1
            if not cyclic:
                safe_docked[ck] = pk
        base["docked"] = safe_docked
        docked_children = set(safe_docked.keys())

        # 2) Normalize pinned (exclude items currently docked as a child under another conversation)
        base["pinned"] = [k for k in _dedupe_keys(raw.get("pinned"), MAX_PINNED) if k not in docked_children]

        # 3) Normalize custom groups (each conversation has one canonical home: docked child, pinned, or one custom group)
        claimed: set[str] = set(docked_children) | set(base["pinned"])
        groups: list[dict[str, Any]] = []
        seen_gids: set[str] = set()
        raw_groups = raw.get("groups")
        if isinstance(raw_groups, list):
            for g in raw_groups:
                if len(groups) >= MAX_GROUPS or not isinstance(g, dict):
                    continue
                gid = str(g.get("id") or "").strip()
                if not GROUP_ID_RE.fullmatch(gid) or gid in seen_gids:
                    gid = f"grp_{secrets.token_hex(4)}"
                seen_gids.add(gid)
                name = str(g.get("name") or "").strip()[:60] or "未命名分组"
                color = str(g.get("color") or "blue").strip()
                if color not in ALLOWED_COLORS:
                    color = "blue"
                sort = g.get("sort") if g.get("sort") in ALLOWED_SORTS else "manual"
                collapsed = bool(g.get("collapsed") is True)
                folder = str(g.get("folder") or "").strip()[:512]
                g_items: list[str] = []
                for k in _dedupe_keys(g.get("items"), MAX_ITEMS_PER_GROUP):
                    if k not in claimed:
                        claimed.add(k)
                        g_items.append(k)
                entry: dict[str, Any] = {
                    "id": gid,
                    "name": name,
                    "color": color,
                    "items": g_items,
                    "sort": sort,
                    "collapsed": collapsed,
                }
                if folder:
                    entry["folder"] = folder
                    entry["default_folder_for_new"] = g.get("default_folder_for_new") is not False
                agent = g.get("default_agent")
                if isinstance(agent, str) and re.fullmatch(r"[a-z][a-z0-9_-]{0,63}", agent):
                    entry["default_agent"] = agent
                groups.append(entry)
        base["groups"] = groups

        # 3b) Relay chains: a chain keeps at most one place in pinned + groups, stored under its latest key
        chains = self.relations.relay_chains(MAX_CHAINS) if self.relations is not None else []
        base["chains"] = chains
        latest_of: dict[str, str] = {}
        for ch in chains:  # newest chain first; a key already taken stays with that chain
            if ch["latest"] in docked_children:
                continue
            for k in ch["keys"]:
                latest_of.setdefault(k, ch["latest"])
        placed: set[str] = set()

        def place(items: list[str]) -> list[str]:
            out: list[str] = []
            for k in items:
                lk = latest_of.get(k)
                if lk is None:
                    out.append(k)
                elif lk not in placed:
                    placed.add(lk)
                    out.append(lk)
            return out

        base["pinned"] = place(base["pinned"])
        for g in groups:
            g["items"] = place(g["items"])

        # 4) Normalize project_order
        raw_po = raw.get("project_order")
        if isinstance(raw_po, list):
            po: list[str] = []
            seen_po: set[str] = set()
            for item in raw_po:
                if not isinstance(item, str):
                    continue
                s = item.strip()[:320]
                if not s or s in seen_po:
                    continue
                seen_po.add(s)
                po.append(s)
                if len(po) >= MAX_PROJECTS:
                    break
            base["project_order"] = po

        # 5) Prune meta_cache to referenced keys only
        referenced: set[str] = set(base["pinned"])
        for g in groups:
            referenced.update(g["items"])
        referenced.update(safe_docked.keys())
        referenced.update(safe_docked.values())

        meta_cache: dict[str, dict[str, str]] = {}
        raw_meta = raw.get("meta_cache")
        if isinstance(raw_meta, dict):
            for k, v in raw_meta.items():
                if isinstance(k, str) and k in referenced:
                    cleaned = _clean_meta(v)
                    if cleaned:
                        meta_cache[k] = cleaned
        base["meta_cache"] = meta_cache
        return base

    def _read_unlocked(self) -> dict[str, Any]:
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return self._normalize({}) if self.relations is not None else self._default()
        return self._normalize(raw)

    def _write_unlocked(self, state: dict[str, Any]) -> dict[str, Any]:
        state["updated_at"] = int(time.time() * 1000)
        normalized = self._normalize(state)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(f".tmp.{os.getpid()}.{threading.get_ident()}")
        payload = json.dumps(normalized, ensure_ascii=False, indent=2)
        tmp.write_text(payload, encoding="utf-8")
        os.replace(tmp, self.path)
        return normalized

    def get(self) -> dict[str, Any]:
        with self.lock:
            return self._read_unlocked()

    def revision(self) -> int:
        with self.lock:
            rel_rev = self.relations.revision() if self.relations is not None else None
            try:
                stat = os.stat(self.path)
                key = (stat.st_mtime_ns, stat.st_size, rel_rev)
            except OSError:
                key = (None, None, rel_rev)
            if self._revision is None or self._revision[0] != key:
                layout = self._read_unlocked()
                self._revision = (key, layout_revision(layout))
            return self._revision[1]

    def _undock(self, state, key):
        if self.relations is not None:
            if isinstance(self._snaps, dict) and key not in self._snaps:
                self._snaps[key] = self.relations.child_snapshot(*key.split(':', 1))
            self.relations.unlink_dock(*key.split(':', 1))
        state["docked"].pop(key, None)

    def _dock(self, state, key, parent_key):
        if self.relations is not None:
            if isinstance(self._snaps, dict) and key not in self._snaps:
                self._snaps[key] = self.relations.child_snapshot(*key.split(':', 1))
            self.relations.link(parent_key.split(':', 1), key.split(':', 1), 'manual', replace=True)
        state["docked"][key] = parent_key

    def apply(self, body: dict[str, Any], known_folders=None) -> dict[str, Any]:
        if not isinstance(body, dict):
            raise ValueError("请求格式无效")
        with self.lock:
            self._snaps = {}
            try:
                state = self._read_unlocked()
                before = copy.deepcopy(state)
                saved = self._apply_unlocked(body, state, known_folders)
                if str(body.get('action')).strip() == 'sync_meta':
                    return saved
                token = 'und_' + secrets.token_hex(8)
                after = copy.deepcopy({k: saved[k] for k in STRUCTURE})
                self._undo[token] = (time.monotonic(), before, after, self._snaps)
                if len(self._undo) > UNDO_KEEP:
                    self._undo.popitem(last=False)
                return {**saved, 'undo_token': token}
            finally:
                self._snaps = None

    def undo(self, token) -> dict:
        with self.lock:
            entry = self._undo.get(token)
            if not entry or time.monotonic() - entry[0] > UNDO_SECONDS:
                self._undo.pop(token, None)
                raise ValueError('这一步已经不能撤销了（只能在 10 秒内撤销）')
            _, before, after, snaps = entry
            current = self._read_unlocked()
            if any(current[k] != after[k] for k in STRUCTURE):
                raise ValueError('这之后侧栏又改过，不能撤销这一步')
            del self._undo[token]
            for key, snapshot in snaps.items():
                self.relations.restore_child(*key.split(':', 1), snapshot)
            before['meta_cache'].update(current['meta_cache'])
            return {**self._write_unlocked(before), 'undone': True}

    def _apply_unlocked(self, body, state, known_folders):
        def group_folder(raw):
            folder = clean_group_folder(raw)
            if folder and known_folders is not None and not any(
                os.path.normcase(os.path.normpath(path)) == os.path.normcase(folder)
                for path in known_folders
            ):
                raise ValueError('手机上只能选电脑上已有的项目文件夹')
            return folder

        def default_agent():
            from agents import registry
            value = body.get('default_agent', '')
            if value != '' and value not in [agent.id for agent in registry.load()]:
                raise ValueError(f'不认识的助手：{value}')
            return value

        if "layout" in body and isinstance(body["layout"], dict) and not body.get("action"):
            return self._write_unlocked(dict(body["layout"]))

        action = str(body.get("action") or "").strip()
        if not action:
            raise ValueError("缺少布局操作类型")

        # Merge optional metadata dictionary or single meta record
        def remember_meta(k: str, m: Any) -> None:
            cleaned = _clean_meta(m)
            if cleaned:
                state["meta_cache"][k] = cleaned

        if isinstance(body.get("metas"), dict):
            for mk, mv in body["metas"].items():
                if isinstance(mk, str) and KEY_RE.fullmatch(mk.strip()):
                    remember_meta(mk.strip(), mv)

        if action == "create_group":
            name = str(body.get("name") or "").strip()[:60]
            if not name:
                raise ValueError("请输入分组名称")
            if len(state["groups"]) >= MAX_GROUPS:
                raise ValueError("自定义分组数量已达上限")
            color = str(body.get("color") or "blue").strip()
            if color not in ALLOWED_COLORS:
                color = "blue"
            folder = group_folder(body.get("folder"))
            agent = default_agent()
            gid = f"grp_{secrets.token_hex(4)}"
            while any(g["id"] == gid for g in state["groups"]):
                gid = f"grp_{secrets.token_hex(4)}"
            init_items = _dedupe_keys(body.get("items"), MAX_ITEMS_PER_GROUP)
            if init_items:
                init_set = set(init_items)
                for k in init_items:
                    self._undock(state, k)
                for g in state["groups"]:
                    g["items"] = [x for x in g["items"] if x not in init_set]
            new_group: dict[str, Any] = {
                "id": gid,
                "name": name,
                "color": color,
                "items": init_items,
                "sort": "manual",
                "collapsed": False,
            }
            if folder:
                new_group["folder"] = folder
                new_group["default_folder_for_new"] = body.get("default_folder_for_new") is not False
            if agent:
                new_group["default_agent"] = agent
            state["groups"].insert(0, new_group)
            saved = self._write_unlocked(state)
            return {**saved, "created_group_id": gid}

        if action in ("rename_group", "bind_folder", "set_group_defaults"):
            gid = str(body.get("group_id") or "").strip()
            hit = next((g for g in state["groups"] if g["id"] == gid), None)
            if not hit:
                raise ValueError("找不到这个分组")
            if action == "set_group_defaults":
                if "default_agent" in body:
                    hit["default_agent"] = default_agent()
                if "default_folder_for_new" in body:
                    if not hit.get("folder"):
                        raise ValueError("这个分组还没绑文件夹")
                    if not isinstance(body["default_folder_for_new"], bool):
                        raise ValueError("默认文件夹选项必须是布尔值")
                    hit["default_folder_for_new"] = body["default_folder_for_new"]
                return self._write_unlocked(state)
            if action == "rename_group" and "name" in body:
                name = str(body.get("name") or "").strip()[:60]
                if not name:
                    raise ValueError("分组名称不能为空")
                hit["name"] = name
            if action == "rename_group" and "color" in body and str(body.get("color")) in ALLOWED_COLORS:
                hit["color"] = str(body["color"])
            if "folder" in body:
                raw = str(body.get("folder") or "").strip()
                # A phone renaming a group sends the folder it already has: check only a folder that changes (12-14 D2 glue).
                if action == "bind_folder" or raw != hit.get("folder", ""):
                    folder = group_folder(raw)
                    if folder:
                        hit["folder"] = folder
                        hit.setdefault("default_folder_for_new", True)
                    else:
                        hit.pop("folder", None)
                        hit.pop("default_folder_for_new", None)
            return self._write_unlocked(state)

        if action == "delete_group":
            gid = str(body.get("group_id") or "").strip()
            before = len(state["groups"])
            state["groups"] = [g for g in state["groups"] if g["id"] != gid]
            if len(state["groups"]) == before:
                raise ValueError("找不到这个分组")
            return self._write_unlocked(state)

        if action == "toggle_group":
            gid = str(body.get("group_id") or "").strip()
            if gid == "__pinned__":
                if "collapsed" in body:
                    state["pinned_collapsed"] = bool(body["collapsed"])
                else:
                    state["pinned_collapsed"] = not state["pinned_collapsed"]
                return self._write_unlocked(state)
            hit = next((g for g in state["groups"] if g["id"] == gid), None)
            if not hit:
                raise ValueError("找不到这个分组")
            if "collapsed" in body:
                hit["collapsed"] = bool(body["collapsed"])
            else:
                hit["collapsed"] = not hit["collapsed"]
            return self._write_unlocked(state)

        if action == "set_group_sort":
            gid = str(body.get("group_id") or "").strip()
            sort = str(body.get("sort") or "")
            if sort not in ALLOWED_SORTS:
                raise ValueError("排序方式无效")
            if gid == "__pinned__":
                state["pinned_sort"] = sort
                return self._write_unlocked(state)
            hit = next((g for g in state["groups"] if g["id"] == gid), None)
            if not hit:
                raise ValueError("找不到这个分组")
            hit["sort"] = sort
            return self._write_unlocked(state)

        if action == "reorder_groups":
            order = body.get("group_ids")
            if not isinstance(order, list):
                raise ValueError("分组顺序列表无效")
            by_id = {g["id"]: g for g in state["groups"]}
            reordered: list[dict[str, Any]] = []
            seen: set[str] = set()
            for gid in order:
                if isinstance(gid, str) and gid in by_id and gid not in seen:
                    seen.add(gid)
                    reordered.append(by_id[gid])
            for g in state["groups"]:
                if g["id"] not in seen:
                    reordered.append(g)
            state["groups"] = reordered
            return self._write_unlocked(state)

        if action == "move_item":
            key = valid_conv_key(body.get("key"))
            remember_meta(key, body.get("meta"))
            target_kind = str(body.get("target_kind") or "").strip()
            raw_index = body.get("index")
            idx = int(raw_index) if isinstance(raw_index, (int, float)) and not isinstance(raw_index, bool) else None

            chain_keys = next((ch["keys"] for ch in state.get("chains", []) if key in ch["keys"]), [])
            if chain_keys and target_kind == "parent":
                raise ValueError("接力链里的对话暂时不能挂到别的对话下")
            drop = {key, *chain_keys}

            if target_kind == "pinned":
                self._undock(state, key)
                for g in state["groups"]:
                    g["items"] = [x for x in g["items"] if x not in drop]
                state["pinned"] = [x for x in state["pinned"] if x not in drop]
                pos = len(state["pinned"]) if idx is None else max(0, min(len(state["pinned"]), idx))
                state["pinned"].insert(pos, key)
                state["pinned_collapsed"] = False
                if idx is not None:
                    state["pinned_sort"] = "manual"
                return self._write_unlocked(state)

            if target_kind == "group":
                gid = str(body.get("target_id") or "").strip()
                hit = next((g for g in state["groups"] if g["id"] == gid), None)
                if not hit:
                    raise ValueError("找不到目标分组")
                was_in_same = any(k in hit["items"] for k in drop)
                self._undock(state, key)
                state["pinned"] = [x for x in state["pinned"] if x not in drop]
                for g in state["groups"]:
                    g["items"] = [x for x in g["items"] if x not in drop]
                pos = len(hit["items"]) if idx is None else max(0, min(len(hit["items"]), idx))
                hit["items"].insert(pos, key)
                hit["collapsed"] = False
                if was_in_same and idx is not None:
                    hit["sort"] = "manual"
                return self._write_unlocked(state)

            if target_kind == "parent":
                parent_key = valid_conv_key(body.get("target_id"))
                if parent_key == key:
                    raise ValueError("不能将对话挂靠到它自己下面")
                remember_meta(parent_key, body.get("parent_meta"))
                # Check cycle before docking
                cur_p: str | None = parent_key
                depth = 0
                while cur_p is not None:
                    if cur_p == key:
                        raise ValueError("不能形成循环挂靠")
                    if depth >= 5:
                        raise ValueError("挂靠层级过深")
                    cur_p = state["docked"].get(cur_p)
                    depth += 1
                state["pinned"] = [x for x in state["pinned"] if x != key]
                for g in state["groups"]:
                    g["items"] = [x for x in g["items"] if x != key]
                self._dock(state, key, parent_key)
                return self._write_unlocked(state)

            if target_kind == "ungrouped":
                self._undock(state, key)
                state["pinned"] = [x for x in state["pinned"] if x not in drop]
                for g in state["groups"]:
                    g["items"] = [x for x in g["items"] if x not in drop]
                return self._write_unlocked(state)

            raise ValueError("未知的目标挂靠位置")

        if action == "unpin_item":
            key = valid_conv_key(body.get("key"))
            chain_keys = next((ch["keys"] for ch in state.get("chains", []) if key in ch["keys"]), [])
            drop = {key, *chain_keys}
            state["pinned"] = [x for x in state["pinned"] if x not in drop]
            return self._write_unlocked(state)

        if action == "undock_item":
            key = valid_conv_key(body.get("key"))
            self._undock(state, key)
            return self._write_unlocked(state)

        if action == "reorder_projects":
            order = body.get("project_order")
            if not isinstance(order, list):
                raise ValueError("项目顺序列表无效")
            state["project_order"] = [str(x).strip()[:320] for x in order if isinstance(x, str) and str(x).strip()]
            return self._write_unlocked(state)

        if action == "sync_meta":
            return self._write_unlocked(state)

        raise ValueError(f"不支持的布局操作：{action}")


LAYOUT_ROWS_MAX = 600


def layout_keys(layout: dict) -> list[str]:
    groups = (group.get("items", []) for group in layout.get("groups", []))
    pairs = layout.get("docked", {}).items()
    seen = {}
    for key in chain(layout.get("pinned", []), chain.from_iterable(groups), chain.from_iterable(pairs)):
        seen[key] = None
        if len(seen) == LAYOUT_ROWS_MAX:
            break
    return list(seen)


def layout_rows(layout: dict, catalog: list[dict], apps, apply_status=None) -> dict[str, dict]:
    import chat_history
    import chats
    from agents.base import child_row

    # Catalog records are internal. Codex and Claude derive status from the
    # transcript, and the live overlay below only knows recently observed turns.
    keys = layout_keys(layout)
    wanted = set(keys)
    index = {f"{row['app']}:{row['id']}": row for row in catalog
             if row['app'] in apps and f"{row['app']}:{row['id']}" in wanted}
    rows = []
    for key in keys:
        item = index.get(key)
        if item is None:
            continue
        try:
            row = child_row(item) if item.get('kind') else chat_history.conversation_row(item)
        except (OSError, chats.ChatError, ValueError, KeyError):
            # A moved or partially written transcript must not hide other groups.
            row = chats.public(item) | {'status': item.get('status') or 'unknown',
                                        'preview': item.get('preview') or ''}
        rows.append(row)
    if apply_status is not None:
        rows = apply_status(rows)
    return {f"{row['app']}:{row['id']}": row for row in rows}


def layout_revision(layout: dict) -> int:
    fields = ("pinned", "pinned_sort", "pinned_collapsed", "groups", "docked", "project_order", "chains")
    payload = json.dumps([layout.get(key) for key in fields], ensure_ascii=False,
                         sort_keys=True, separators=(",", ":"))
    return zlib.crc32(payload.encode("utf-8"))


# Assistant links can point anywhere. Only hand listed document and media types to the default app.
# Reveal scripts, active browser formats, macro-enabled Office extensions, archives and shortcuts instead.
LOOPBACK_IPS = ("127.0.0.1", "::1")
TEXT_OPEN_LIMIT = 2 * 1024 * 1024
NOTEPAD = os.path.join(os.environ.get("SystemRoot") or r"C:\Windows", "System32", "notepad.exe")
OPENABLE_EXTS = frozenset({
    ".txt", ".md", ".markdown", ".log", ".csv", ".tsv", ".json", ".xml", ".yaml", ".yml", ".toml", ".ini",
    ".pdf", ".rtf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".odt", ".ods", ".odp",
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".tif", ".tiff", ".ico",
    ".mp3", ".wav", ".m4a", ".flac", ".ogg", ".mp4", ".mov", ".mkv", ".avi", ".webm",
})
PROXY_HEADERS = (
    "Tailscale-User-Login",
    "X-Forwarded-For",
    "X-Real-IP",
    "X-AgentRemote-Relay",
)


def _parse_local_href(raw_href: str, cwd: str = "") -> Path:
    s = str(raw_href or "").strip()
    if not s:
        raise ValueError("路径为空")
    s = re.sub(r"#L\d+(?:C\d+)?(?:-L?\d+)?$", "", s, flags=re.IGNORECASE)
    if s.lower().startswith("file:"):
        sp = urlsplit(s)
        if sp.netloc and sp.netloc.lower() not in ("localhost", "127.0.0.1"):
            raise ValueError("不支持打开远程网络共享路径")
        s = unquote(sp.path)
        if re.match(r"^/[A-Za-z]:[\\/]", s):
            s = s[1:]
    else:
        s = unquote(s)
    s = s.replace("/", "\\").strip()
    if re.match(r"^[A-Za-z]:\\", s):
        drive, rest = s[:2], s[2:]
        rest = re.sub(r"(?::\d+){1,2}(?:-\d+)?$", "", rest)
        if ":" in rest:
            raise ValueError("不支持打开包含附加数据流的路径")
        s = drive + rest
    else:
        s = re.sub(r"(?::\d+){1,2}(?:-\d+)?$", "", s)
        if ":" in s:
            raise ValueError("路径格式无效")
    if s.startswith("\\\\"):
        raise ValueError("不支持打开网络共享路径")
    cand = Path(s)
    if not cand.is_absolute():
        if not cwd or not Path(cwd).is_absolute() or Path(cwd).drive.startswith(chr(92)):
            raise ValueError("相对路径缺少对话工作目录，无法直接定位")
        cand = Path(cwd) / cand
    return Path(os.path.normpath(cand))


def _menu_path(body, history):
    file_id = body.get("file_id")
    if file_id:
        reg = getattr(history, "files", {}).get((body.get("app"), body.get("id"), file_id))
        if not reg or not reg.get("path"):
            raise FileNotFoundError("文件引用已失效，请刷新来源对话")
        return Path(reg["path"]), reg
    if body.get("literal"):
        path = Path(str(body.get("href") or ""))
        if not path.is_absolute():
            raise ValueError("需要完整路径")
        return Path(os.path.normpath(path)), None
    return _parse_local_href(body.get("href") or body.get("path"), body.get("cwd") or ""), None


def _inspect_menu_path(path):
    import file_policy
    reason, st = file_policy.inspect(str(path), fresh=True, console=True)
    if reason not in (None, "folder", "missing"):
        raise PermissionError("此位置不允许本机文件操作")
    return reason, st


def resolve_local_target(body, *, client_ip, headers, history=None, files=None):
    import chat_history
    import office_preview
    if client_ip not in LOOPBACK_IPS or any((headers or {}).get(h) for h in PROXY_HEADERS):
        raise PermissionError("仅允许电脑本机解析文件")
    if not isinstance(body, dict):
        raise ValueError("请求参数无效")
    target, reg = _menu_path(body, history)
    reason, st = _inspect_menu_path(target)
    if reason == "missing" and not reg:
        raise FileNotFoundError("文件已移动或删除")
    folder = reason == "folder"
    project = Path(body.get("project", body.get("cwd")) or ".")
    suffix = target.suffix.lower()
    notepad_ok = (not folder and reason != "missing" and st is not None
                  and suffix not in OPENABLE_EXTS and _plain_text_file(target, st))
    view = (reg or {}).get("view") or chat_history._file_view(suffix)
    return {"path": str(target), "name": target.name or str(target), "parent": str(target.parent),
            "relative": str(target.relative_to(project)) if project.is_absolute() and target.is_relative_to(project) else None,
            "missing": reason == "missing", "folder": folder, "can_open": folder or suffix in OPENABLE_EXTS or notepad_ok,
            "open_with": "notepad" if notepad_ok else "",
            "can_preview": folder or suffix == ".zip" or bool(office_preview.offers(target))
                           or view in ("code", "text", "table", "pdf", "markdown", "svg", "image", "html"),
            "reference": files.entry(target, st) if files and st else None}


def _select_in_explorer(target: Path) -> None:
    """Ask the shell to select one item, with no command-line path parsing."""
    try:
        import pythoncom
        import pywintypes
        from win32com.shell import shell
    except ImportError as exc:
        raise OSError("无法加载 Windows 文件定位组件") from exc
    # Requests run on HTTP worker threads. Each one needs its own COM scope.
    try:
        pythoncom.CoInitializeEx(pythoncom.COINIT_APARTMENTTHREADED)
        try:
            pidl, _ = shell.SHParseDisplayName(str(target), 0)
            if not pidl:
                raise OSError("无法解析资源管理器位置")
            shell.SHOpenFolderAndSelectItems(pidl[:-1], [pidl[-1:]], 0)
        finally:
            pythoncom.CoUninitialize()
    except (pythoncom.com_error, pywintypes.error) as exc:
        raise OSError("资源管理器无法选中该项目") from exc


def open_local_target(
    body: dict[str, Any],
    *,
    client_ip: str,
    headers: Any,
    history: Any = None,
    opener: Any = None,
    explorer_runner: Any = None,
    revealer: Any = None,
    notepad: Any = None,
) -> dict[str, Any]:
    """Open a local file or folder directly on this Windows PC (strictly loopback-only)."""
    if client_ip not in LOOPBACK_IPS:
        raise PermissionError("仅允许在电脑本机中控台打开本地路径")
    if headers is not None:
        for h in PROXY_HEADERS:
            if headers.get(h):
                raise PermissionError("远程代理连接不允许调用本机打开操作")

    if not isinstance(body, dict):
        raise ValueError("请求参数无效")

    mode = str(body.get("mode") or "open").strip().lower()
    if mode not in ("open", "reveal"):
        mode = "open"

    target, _ = _menu_path(body, history)
    _inspect_menu_path(target)

    if not target.exists():
        raise FileNotFoundError(f"电脑上没找到：{target}")

    run_explorer = explorer_runner or (lambda args: subprocess.Popen(args))
    run_open = opener or getattr(os, "startfile", None)

    folder = target.is_dir()
    if folder and (mode == "open" or target.parent == target):
        run_explorer(["explorer.exe", str(target)])
        return {"ok": True, "opened": "folder", "path": str(target), "text": f"已打开文件夹「{target.name or str(target)}」"}

    if mode == "open" and target.suffix.lower() not in OPENABLE_EXTS and _plain_text_file(target, target.stat()):
        (notepad or (lambda p: subprocess.Popen([NOTEPAD, p])))(str(target))
        return {"ok": True, "opened": "notepad", "path": str(target), "text": f"已用记事本打开「{target.name}」"}

    if mode == "reveal" or target.suffix.lower() not in OPENABLE_EXTS or run_open is None:
        try:
            (revealer or _select_in_explorer)(target)
        except OSError:
            # Never execute the target as a fallback. Only open its verified parent.
            parent = target.parent
            if not parent.is_dir():
                raise FileNotFoundError("找不到文件所在的目录")
            run_explorer(["explorer.exe", str(parent)])
            return {"ok": True, "opened": "folder", "path": str(parent),
                    "text": f"已打开所在文件夹，未能选中「{target.name}」"}
        return {"ok": True, "opened": "reveal", "path": str(target), "text": f"已在资源管理器中选中「{target.name}」"}

    run_open(str(target))
    return {"ok": True, "opened": "file", "path": str(target), "text": f"已用默认程序打开「{target.name}」"}


def _extract_line_anchor(raw_href: str) -> int | None:
    s = str(raw_href or "").strip()
    if not s:
        return None
    m = re.search(r"#L(\d+)(?:C\d+)?(?:-L?\d+)?$", s, flags=re.IGNORECASE)
    if m:
        return int(m.group(1))
    # Match trailing :line or :line:col (not Windows drive C:\)
    s_no_proto = re.sub(r"^file:/+", "", s, flags=re.IGNORECASE)
    if re.match(r"^[A-Za-z]:[\\/]", s_no_proto):
        s_no_proto = s_no_proto[2:]
    m2 = re.search(r":(\d+)(?::\d+)?(?:-\d+)?$", s_no_proto)
    if m2:
        return int(m2.group(1))
    return None


def _decode_text_preview(raw: bytes) -> str | None:
    if raw.startswith(b"\xff\xfe"):
        try:
            return raw.decode("utf-16-le")
        except UnicodeDecodeError:
            return None
    if raw.startswith(b"\xfe\xff"):
        try:
            return raw.decode("utf-16-be")
        except UnicodeDecodeError:
            return None
    if b"\x00" in raw[:4096]:
        return None
    for enc in ("utf-8-sig", "utf-8", "gb18030"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return None


def _plain_text_file(target: Path, st) -> bool:
    if not stat.S_ISREG(st.st_mode) or st.st_size > TEXT_OPEN_LIMIT:
        return False
    try:
        with target.open("rb") as stream:
            return _decode_text_preview(stream.read(65536)) is not None
    except OSError:
        return False


def preview_local_target(
    body: dict[str, Any],
    *,
    client_ip: str,
    headers: Any,
    history: Any = None,
) -> dict[str, Any]:
    """Read local file or directory contents for the PC desktop right-hand preview pane (strictly loopback-only)."""
    import base64
    import chat_history
    import file_policy
    import file_resources
    import file_text
    import office_preview

    if client_ip not in LOOPBACK_IPS:
        raise PermissionError("仅允许在电脑本机中控台预览本地文件")
    if headers is not None:
        for h in PROXY_HEADERS:
            if headers.get(h):
                raise PermissionError("远程代理连接不允许调用本机预览接口")

    if not isinstance(body, dict):
        raise ValueError("请求参数无效")

    target, reg = _menu_path(body, history)
    raw_href = str(body.get("href") or body.get("path") or "").strip()
    line = body.get("line")
    if isinstance(line, (int, float)) and not isinstance(line, bool) and int(line) > 0:
        line_num: int | None = int(line)
    else:
        line_num = _extract_line_anchor(raw_href) or (int(reg["line"]) if reg and reg.get("line") else None)

    reason, st = file_policy.inspect(str(target), fresh=True, console=True)
    if reason == "denied":
        raise PermissionError("这个路径指向别处，或是设备名、特殊文件，中控台不打开")
    if reason == "not_local":
        raise PermissionError("仅支持预览本机磁盘上的文件")
    if reason in ("missing", "not_found") or not target.exists():
        raise FileNotFoundError(f"电脑上没找到：{target}")

    if reason == "folder" or target.is_dir():
        import heapq
        entries: list[dict[str, Any]] = []
        raw_items: list[tuple[bool, str, os.DirEntry[str]]] = []
        total_entries = 0
        try:
            with os.scandir(target) as it:
                for de in it:
                    total_entries += 1
                    try:
                        is_d = de.is_dir(follow_symlinks=False)
                    except OSError:
                        is_d = False
                    raw_items.append((not is_d, de.name.casefold(), de))
        except PermissionError as exc:
            raise PermissionError(f"没有权限读取文件夹：{target.name}") from exc
        top_items = heapq.nsmallest(320, raw_items, key=lambda t: (t[0], t[1])) if len(raw_items) > 640 else sorted(raw_items, key=lambda t: (t[0], t[1]))[:320]
        for not_dir, _folded, de in top_items:
            if len(entries) >= 300:
                break
            try:
                is_dir = not not_dir
                c_path = de.path
                if not is_dir:
                    c_reason, c_st = file_policy.inspect(c_path, fresh=False, console=True)
                    if c_reason == "denied":
                        continue
                else:
                    c_st = de.stat(follow_symlinks=False)
                suffix = "" if is_dir else os.path.splitext(de.name)[1].lstrip(".").lower()
                entries.append({
                    "name": de.name,
                    "path": c_path,
                    "is_dir": is_dir,
                    "ext": suffix,
                    "size": 0 if is_dir or not c_st else int(c_st.st_size),
                    "modified": int(c_st.st_mtime * 1000) if c_st else None,
                })
            except OSError:
                continue
        return {
            "ok": True,
            "kind": "folder",
            "view": "folder",
            "name": target.name or str(target),
            "path": str(target),
            "entries": entries,
            "truncated": total_entries > len(entries),
            "total_entries": total_entries,
        }

    st = st or target.stat()
    size = int(st.st_size)
    suffix = target.suffix.lower()
    ext = suffix.lstrip(".")
    view = chat_history._file_view(suffix)
    lang = file_text.lang_for(suffix)
    mime = chat_history._file_mime(suffix, view)
    is_office = office_preview.offers(target)

    base_info: dict[str, Any] = {
        "ok": True,
        "name": target.name,
        "path": str(target),
        "ext": ext,
        "size": size,
        "modified": int(st.st_mtime * 1000),
        "line": line_num,
        "lang": lang,
        "mime": "image/svg+xml" if suffix == ".svg" else ("text/html; charset=utf-8" if view == "html" else mime),
        "preview": "pdf" if is_office else None,
    }

    # 1) ZIP archive listing
    if view == "archive" and suffix == ".zip":
        listing = file_resources.zip_entries(target)
        return {**base_info, "kind": "archive", "view": "archive", **listing}

    # 2) SVG (both text and base64 for flexible image/code rendering)
    if suffix == ".svg" and size <= (8 << 20):
        raw = target.read_bytes()
        txt = _decode_text_preview(raw) or ""
        return {
            **base_info,
            "kind": "image",
            "view": "svg",
            "text": txt,
            "b64": base64.b64encode(raw).decode("ascii"),
        }

    defer_binary = bool(body.get("defer_binary"))

    # 3) Raster images
    if view == "image":
        if size > (16 << 20):
            return {**base_info, "kind": "download", "view": "download", "note": "图片超过 16 MB，请点「本机打开」查看"}
        if defer_binary:
            return {**base_info, "kind": "image", "view": "image", "binary_stream": True}
        raw = target.read_bytes()
        return {**base_info, "kind": "image", "view": "image", "b64": base64.b64encode(raw).decode("ascii")}

    # 4) Native PDF or Office -> PDF preview
    if view == "pdf":
        if size > (24 << 20):
            return {**base_info, "kind": "download", "view": "download", "note": "PDF 超过 24 MB，请点「本机打开」查看"}
        if defer_binary:
            return {**base_info, "kind": "pdf", "view": "pdf", "mime": "application/pdf", "binary_stream": True}
        raw = target.read_bytes()
        return {**base_info, "kind": "pdf", "view": "pdf", "mime": "application/pdf", "b64": base64.b64encode(raw).decode("ascii")}

    if is_office and body.get("want_pdf", True) and size <= (16 << 20):
        try:
            pdf_file = office_preview.pdf(target)
            pdf_size = int(pdf_file.stat().st_size)
            if pdf_size > (24 << 20):
                return {**base_info, "kind": "download", "view": "download", "note": "转换后的 PDF 超过 24 MB，请点「本机打开」查看"}
            if defer_binary:
                return {
                    **base_info,
                    "kind": "pdf",
                    "view": "pdf",
                    "office_converted": True,
                    "mime": "application/pdf",
                    "size": pdf_size,
                    "binary_stream": True,
                }
            pdf_bytes = pdf_file.read_bytes()
            return {
                **base_info,
                "kind": "pdf",
                "view": "pdf",
                "office_converted": True,
                "mime": "application/pdf",
                "b64": base64.b64encode(pdf_bytes).decode("ascii"),
            }
        except Exception as exc:
            return {**base_info, "kind": "download", "view": "download", "note": f"本机 Office 转换未完成（{exc}），可直接点「本机打开」"}

    # 5) Markdown, HTML, CSV/TSV tables, code & plain text
    # Standalone HTML often contains complete base64 screenshots. Never parse a cut-off
    # script/image as the page. Keep ordinary source files on the existing 2 MiB budget.
    max_text = (32 if view == "html" else 2) << 20
    if view == "html" and size > max_text:
        return {**base_info, "kind": "download", "view": "download",
                "note": "HTML 超过 32 MB 本地预览上限，请用「本机打开」查看完整页面"}
    if view in ("markdown", "table", "html", "code", "text") or (size > 0 and file_text.probe(target, st)) or size == 0:
        with target.open("rb") as fh:
            chunk = fh.read(max_text)
        decoded = "" if size == 0 else _decode_text_preview(chunk)
        if decoded is not None:
            actual_view = view if view != "none" else ("code" if lang else "text")
            return {
                **base_info,
                "kind": "text",
                "view": actual_view,
                "text": decoded,
                "truncated": size > len(chunk),
                "total_size": size,
            }

    return {**base_info, "kind": "download", "view": "download", "note": "此文件为二进制格式，可点上方「本机打开」直接查看"}


def resolve_preview_binary(
    body: dict[str, Any],
    *,
    client_ip: str = "",
    headers: Any = None,
    history: Any = None,
) -> tuple[Path, str]:
    """Validate and resolve a local raster image, PDF, or Office-converted PDF for direct streaming."""
    import chat_history
    import file_policy
    import office_preview

    if client_ip not in LOOPBACK_IPS:
        raise PermissionError("仅允许本机桌面端预览本地文件")
    if headers is not None:
        for h in PROXY_HEADERS:
            if headers.get(h):
                raise PermissionError("远程代理连接不允许调用本机预览接口")
    if not isinstance(body, dict):
        raise ValueError("请求参数无效")

    target, _ = _menu_path(body, history)

    reason, st = file_policy.inspect(str(target), fresh=True, console=True)
    if reason == "denied":
        raise PermissionError("这个路径指向别处，或是设备名、特殊文件，中控台不打开")
    if reason == "not_local":
        raise PermissionError("仅支持预览本机磁盘上的文件")
    if reason in ("missing", "not_found") or not target.exists() or target.is_dir():
        raise FileNotFoundError(f"电脑上没找到可预览的文件：{target}")

    st = st or target.stat()
    size = int(st.st_size)
    suffix = target.suffix.lower()
    view = chat_history._file_view(suffix)
    mime = chat_history._file_mime(suffix, view)

    if office_preview.offers(target) and body.get("want_pdf", True):
        if size > (16 << 20):
            raise ValueError("Office 源文件超过 16 MB，请点「本机打开」查看")
        pdf_file = office_preview.pdf(target)
        if int(pdf_file.stat().st_size) > (24 << 20):
            raise ValueError("转换后的 PDF 超过 24 MB，请点「本机打开」查看")
        return pdf_file, "application/pdf"

    if view == "pdf":
        if size > (24 << 20):
            raise ValueError("PDF 超过 24 MB，请点「本机打开」查看")
        return target, "application/pdf"

    if view == "image":
        if size > (16 << 20):
            raise ValueError("图片超过 16 MB，请点「本机打开」查看")
        return target, ("image/svg+xml" if suffix == ".svg" else (mime or "application/octet-stream"))

    raise ValueError("此文件不支持二进制流式预览")


SIDECHAT_REQUEST_TTL = 600.0
SIDECHAT_REQUEST_MAX = 200
SIDECHAT_REQUEST_WAIT = 90.0
_SIDECHAT_REQUEST_ID = re.compile(r"^[0-9a-f]{32}$")
_SIDECHAT_REQUESTS: dict[str, dict] = {}
_SIDECHAT_REQUESTS_LOCK = threading.Lock()


def _sidechat_signature(body: dict) -> str:
    parent = body.get("parent") if isinstance(body.get("parent"), dict) else {}
    settings = body.get("settings") if isinstance(body.get("settings"), dict) else {}
    return json.dumps([str(parent.get("app") or ""), str(parent.get("id") or ""), str(body.get("app") or ""),
                       str(body.get("mode") or "side_chat"), str(body.get("text") or ""), str(body.get("quote") or ""),
                       settings, body.get("draft_id"), body.get("attachments"), str(body.get("carry") or "")], ensure_ascii=False, sort_keys=True, default=str)


def create_console_sidechat(server, body):
    rid = body.get("request_id") if isinstance(body, dict) else None
    if rid is None or rid == "":
        return _create_console_sidechat(server, body)
    if not isinstance(rid, str) or not _SIDECHAT_REQUEST_ID.fullmatch(rid):
        raise ValueError("请求编号格式不对，尚未创建侧边对话")
    import chats

    sig = _sidechat_signature(body)
    while True:
        with _SIDECHAT_REQUESTS_LOCK:
            entry = _SIDECHAT_REQUESTS.get(rid)
            if entry is None:
                now = time.monotonic()
                finished = sorted((item["at"], key) for key, item in _SIDECHAT_REQUESTS.items()
                                  if item["done"].is_set())
                for at, key in finished:
                    if at > now - SIDECHAT_REQUEST_TTL and len(_SIDECHAT_REQUESTS) < SIDECHAT_REQUEST_MAX:
                        break
                    del _SIDECHAT_REQUESTS[key]
                entry = {"sig": sig, "done": threading.Event(), "at": now}
                _SIDECHAT_REQUESTS[rid] = entry
                break
            if entry["sig"] != sig:
                raise ValueError("此请求已经提交，不能用同一编号发送不同内容")
        if not entry["done"].wait(SIDECHAT_REQUEST_WAIT):
            raise TimeoutError("上一次同样的请求还在创建，请稍后再看")
        if "result" in entry:
            return {**entry["result"], "repeated": True}
        if "error" in entry:
            raise entry["error"]

    try:
        result = _create_console_sidechat(server, body)
    except Exception as exc:
        with _SIDECHAT_REQUESTS_LOCK:
            if isinstance(exc, (chats.ChatError, ValueError)) and getattr(exc, "not_submitted", True):
                del _SIDECHAT_REQUESTS[rid]
            else:
                entry["error"] = exc
            entry["at"] = time.monotonic()
            entry["done"].set()
        raise
    with _SIDECHAT_REQUESTS_LOCK:
        entry["result"] = result
        entry["at"] = time.monotonic()
        entry["done"].set()
    return result


def match_folder(new_chats: Any, target_app: str, target_agent: Any, parent_cwd: str) -> tuple[str, bool]:
    """The folder a new conversation in target_app uses for work that started in parent_cwd.

    Exact registered folder, else the deepest registered ancestor, else projectless when the agent
    allows it, else the first registered folder. Returns (folder, projectless); folder is "" when
    projectless. Shared by side chats and relay (switching assistants mid-task).
    """
    known_folders = new_chats.folders(target_app if getattr(target_agent, "new_folder_list_own_only", False) else "")
    chosen_folder = ""
    if parent_cwd:
        norm_want = str(Path(parent_cwd).resolve()).casefold()
        exact = next((f["path"] for f in known_folders if f["path"].casefold() == norm_want), "")
        if exact:
            chosen_folder = exact
        else:
            # Find deepest registered ancestor folder (e.g. D:\Work for a worktree under D:\Work\lanes)
            ancestors = [
                f["path"] for f in known_folders
                if norm_want.startswith(f["path"].casefold().rstrip("\\/") + "\\")
            ]
            if ancestors:
                chosen_folder = max(ancestors, key=len)
    if chosen_folder:
        return chosen_folder, False
    if target_agent.can("new_projectless"):
        return "", True
    if known_folders:
        return known_folders[0]["path"], False
    raise ValueError(f"未找到可用于 {target_app} 的工作目录")


SIDE_FULL_MAX = 12000


def _sidechat_context(server, parent_app, parent_id, target_app, carry):
    """Build the context block for the first message of a side chat."""
    if carry not in ("smart", "full") or not (parent_app and parent_id):
        return ""
    import digests
    try:
        body = digests._digests(SimpleNamespace(server=server)).for_target(
            parent_app, parent_id, target_app, "", carry)["body"]
    except Exception as exc:
        log = getattr(server, "log", None)
        if log is not None:
            log.write(f"侧问没带上主对话摘要：{type(exc).__name__}: {exc}")
        return ""
    if len(body) > SIDE_FULL_MAX:
        head, _, rest = body.partition("\n")
        cut = "\n…（更早的省略）\n"
        head = head[:SIDE_FULL_MAX - len(cut)]
        room = SIDE_FULL_MAX - len(head) - len(cut)
        body = head + cut + (rest[-room:] if room else "")
    return digests.wrap("侧边提问", body)


def _create_console_sidechat(server: Any, body: dict[str, Any]) -> dict[str, Any]:
    """Create a silent background SideChat (native Claude btw/fork, native Codex fork, or cross-agent docked side chat)."""
    import chats
    import claude_headless
    from agents import registry as agent_registry

    if not isinstance(body, dict):
        raise ValueError("请求参数无效")

    parent = body.get("parent") if isinstance(body.get("parent"), dict) else {}
    parent_app = str(parent.get("app") or "").strip()
    parent_id = str(parent.get("id") or "").strip()
    parent_title = str(parent.get("title") or "").strip()
    parent_cwd = str(parent.get("cwd") or "").strip()

    parent_item: dict[str, Any] | None = None
    if parent_app and parent_id:
        try:
            parent_item = chats.find(parent_app, parent_id)
        except Exception:
            parent_item = None
        if parent_item:
            if not parent_cwd:
                parent_cwd = str(parent_item.get("cwd") or parent_item.get("origin") or "").strip()
            if not parent_title:
                parent_title = str(parent_item.get("title") or "").strip()

    target_app = str(body.get("app") or parent_app or "claude").strip()
    try:
        target_agent = agent_registry.get(target_app)
    except Exception:
        raise ValueError(f"不支持的助手来源：{target_app}") from None

    mode = str(body.get("mode") or "side_chat").strip()
    if mode not in ("side_chat", "fork", "cross_agent"):
        mode = "side_chat"
    if parent_app and target_app != parent_app:
        mode = "cross_agent"

    images = body.get("attachments", [])
    draft_id = body.get("draft_id")
    if (not isinstance(images, list) or len(images) > 5 or
            any(not isinstance(i, str) or not i for i in images) or len(set(images)) != len(images)):
        raise ValueError("最多添加 5 张不同的图片")
    if images:
        if mode == "fork" or not (
            target_app == "claude" or target_agent.can("new_attachments") or target_app in ("codex", "deepseek")
        ):
            raise ValueError("此侧聊方式暂不支持首条附图，图片未发送")
        if not isinstance(draft_id, str) or not re.fullmatch("[a-f0-9]{32}", draft_id):
            raise ValueError("图片缺少对应的侧聊草稿")
    elif draft_id is not None:
        raise ValueError("图片草稿未包含附件")
    text = str(body.get("text") or "").strip()
    text = chats.clean_text(text or ("请查看这些图片。" if images else ""))
    quote = str(body.get("quote") or "").strip()
    settings = body.get("settings") if isinstance(body.get("settings"), dict) else None

    layout_store: ConsoleLayoutStore = getattr(server, "console_layout", None) or ConsoleLayoutStore()

    def _dock_under_parent(child_app: str, child_id: str, child_title: str, child_folder: str, native_lineage: bool) -> None:
        if native_lineage or not (parent_app and parent_id):
            return
        child_key = f"{child_app}:{child_id}"
        parent_key = f"{parent_app}:{parent_id}"
        child_meta = dict(app=child_app, id=child_id, title=child_title, folder=child_folder)
        parent_meta = dict(app=parent_app, id=parent_id, title=parent_title or "主对话",
                           folder=Path(parent_cwd).name if parent_cwd else "")

        def report(exc):
            if getattr(server, "log", None) is not None:
                server.log.write(f"侧问挂靠没记上：{child_key} → {parent_key}：{exc}")

        if getattr(layout_store, "relations", None) is not None:
            try:
                result = layout_store.relations.link((parent_app, parent_id), (child_app, child_id), "side_chat")
                if result["conflict"]:
                    report("已有其他父对话")
            except Exception as exc:
                report(exc)
            action = dict(action="sync_meta", metas={child_key: child_meta, parent_key: parent_meta})
        else:
            action = dict(action="move_item", key=child_key, target_kind="parent", target_id=parent_key,
                          meta=child_meta, parent_meta=parent_meta)
        try:
            layout_store.apply(action)
        except Exception as exc:
            report(exc)

    carry = str(body.get("carry") or "").strip()
    if carry not in ("", "selection", "smart", "full"):
        raise ValueError("带入方式无效")
    native = mode == "fork"
    context = "" if native else _sidechat_context(server, parent_app, parent_id, target_app, carry)
    carry_info = {"carry": {"mode": carry, "chars": len(context)}} if context else {}

    # Route 1: Claude target (100% direct headless claude.exe — supports native btw SideChat, --fork-session, and cross-agent)
    if target_app == "claude":
        same_claude_parent = parent_app == "claude" and bool(parent_id)
        effective_quote = quote
        if not context and not same_claude_parent and parent_title:
            header_ctx = f"[关联主对话（{parent_app}）：{parent_title}]"
            effective_quote = f"{header_ctx}\n{quote}".strip() if quote else header_ctx
        image_meta: list[dict] = []
        if images:
            import codex_control
            try:
                image_meta = [server.codex.attachment(i, "new:" + draft_id) for i in images]
            except codex_control.ControlError as exc:
                raise ValueError(f"{exc}，侧边对话没有创建") from None
            if sum(int(m.get("original_size") or 0) for m in image_meta) > 50 << 20:
                raise ValueError("图片合计不能超过 50 MB，侧边对话没有创建")
        res = claude_headless.create_sidechat_headless(
            server,
            parent_item=parent_item if same_claude_parent else None,
            parent_id=parent_id if same_claude_parent else "",
            cwd=parent_cwd,
            text=text,
            quote=effective_quote,
            context=context,
            mode=mode if same_claude_parent else "side_chat",
            settings=settings,
            images=image_meta,
        )
        for m in image_meta:
            try:
                m["used"] = True
                server.codex._write_meta(m)
            except Exception as exc:
                if getattr(server, "log", None) is not None:
                    server.log.write(f"侧问图片没标记为已用：{exc}")
        _dock_under_parent("claude", res["id"], res["title"], res["folder"], native_lineage=same_claude_parent)
        return {
            **res,
            **carry_info,
            "parent": parent_id,
            "parent_app": parent_app or "claude",
            "kind": res.get("kind") if same_claude_parent else "side_chat",
        }

    # Build compiled prompt with optional quote / parent context for Codex, DeepSeek, Antigravity
    parts: list[str] = []
    if context:
        parts.append(context)
    elif parent_title and mode in ("side_chat", "cross_agent"):
        parts.append(f"[侧边提问 · 关联主对话：{parent_title}]")
    if quote:
        parts.append("\n".join("> " + ln for ln in quote[:2400].splitlines()))
    parts.append(text)
    compiled_prompt = "\n\n".join(p for p in parts if p)

    # Route 2: Native Codex Fork via codex-app-tools pipe
    if target_app == "codex" and parent_app == "codex" and mode == "fork" and parent_id:
        route, backend = target_agent._backend(server.codex)
        if route == "apptools":
            rid = str(body.get("request_id") or f"sidefork-{secrets.token_hex(12)}")
            forked = backend.fork({
                "id": parent_id,
                "request_id": rid,
                "environment": "same-directory",
                "prompt": compiled_prompt,
            })
            history = getattr(server, "history", None)
            if history is not None and hasattr(history, "invalidate"):
                history.invalidate()
            folder_name = Path(parent_cwd).name if parent_cwd else ""
            return {
                "ok": True,
                "app": "codex",
                **carry_info,
                "id": forked["id"],
                "title": chats.one_line(text, 60) or forked.get("title") or "分叉对话",
                "cwd": parent_cwd,
                "folder": folder_name,
                "kind": "fork",
                "parent": parent_id,
                "parent_app": "codex",
            }

    # Route 3: Silent creation via NewConversations for Codex SideChat, DeepSeek, Antigravity
    new_chats = getattr(server, "new_chats", None)
    if new_chats is None:
        raise RuntimeError("新建会话服务未初始化")

    chosen_folder, projectless = match_folder(new_chats, target_app, target_agent, parent_cwd)

    # The shared creation service checks each image against new:<draft_id>.
    # Never allocate a different draft after the browser uploaded its images.
    rid = draft_id if images else new_chats.create_draft()["request_id"]
    submit_payload: dict[str, Any] = {
        "request_id": rid,
        "app": target_app,
        "folder": "" if projectless else chosen_folder,
        "projectless": projectless,
        "text": compiled_prompt,
        "silent": True,
    }
    if images:
        submit_payload["attachments"] = images
    if settings and (settings.get("model") or settings.get("effort")):
        submit_payload["settings"] = {
            k: v for k, v in settings.items() if k in ("model", "effort") and v
        }
    if parent_app and parent_id and parent_app != target_app:
        submit_payload["parent"] = {"app": parent_app, "id": parent_id}

    new_chats.submit(submit_payload)
    deadline = time.monotonic() + 30.0
    final_st: dict[str, Any] = {}
    while time.monotonic() < deadline:
        final_st = new_chats.status(rid)
        st_name = final_st.get("state")
        if st_name == "accepted":
            break
        if st_name in ("failed", "unconfirmed"):
            raise ValueError(str(final_st.get("message") or "创建侧边对话未完成"))
        # For slow warm-up agents (like Antigravity), once id is assigned and dispatching, we can return if needed
        if final_st.get("id") and st_name == "dispatching" and target_app == "antigravity":
            break
        time.sleep(0.25)

    child_id = str(final_st.get("id") or "").strip()
    if not child_id:
        raise TimeoutError("后台创建侧边对话超时，请稍后在左侧列表查看")

    child_title = chats.one_line(text, 60) or str(final_st.get("title") or "侧边提问")
    folder_name = Path(chosen_folder).name if chosen_folder else ""
    _dock_under_parent(target_app, child_id, child_title, folder_name, native_lineage=False)
    history = getattr(server, "history", None)
    if history is not None and hasattr(history, "invalidate"):
        try:
            history.invalidate()
        except Exception:
            pass
    return {
        "ok": True,
        "app": target_app,
        **carry_info,
        "id": child_id,
        "title": child_title,
        "cwd": chosen_folder or parent_cwd,
        "folder": folder_name,
        "kind": "side_chat",
        "parent": parent_id,
        "parent_app": parent_app,
    }
