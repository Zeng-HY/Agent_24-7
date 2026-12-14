import importlib
import threading

MODULES = ("relations_api", "digests", "linked", "relay", "search_index", "layout_api")
PLANNED = {
    "relations_api": ("/api/console/relations", "/api/console/relations/link", "/api/console/relations/unlink"),
    "digests": ("/api/console/digest", "/api/console/handback"),
    "linked": ("/api/console/linked-preview", "/api/console/linked-settings"),
    "relay": ("/api/console/relay", "/api/console/relay/back", "/api/console/chain"),
    "layout_api": ("/api/console/layout/undo", "/api/console/layout/device"),
    "search_index": ("/api/search",),
}
_lock = threading.Lock()
_table = None
_missing = {}


def reset():
    global _table, _missing
    with _lock:
        _table, _missing = None, {}


def _load(h):
    global _table, _missing
    with _lock:
        if _table is not None:
            return
        table, missing = {}, {}
        for name in MODULES:
            try:
                module = importlib.import_module(name)
                local = getattr(module, "LOCAL_ONLY", ())
                table.update({key: (handler, key in local) for key, handler in module.ROUTES.items()})
            except Exception as exc:
                if isinstance(exc, ModuleNotFoundError) and exc.name == name:
                    message = "这个功能还没装上"
                else:
                    message = "这个功能加载失败，已记入日志"
                    log = getattr(h.server, "log", None)
                    if log is not None:
                        log.write(f"路由模块 {name} 加载失败：{type(exc).__name__}: {exc}")
                missing.update({path: (name, message) for path in PLANNED[name]})
        _missing, _table = missing, table


def dispatch(h, method, path, body=None):
    _load(h)
    route = _table.get((method, path))
    if route:
        handler, local = route
        if local and not h._console_local_only():
            return True
        try:
            handler(h, h._query(), body if body is not None else {})
        except ValueError as exc:
            h._json({"error": str(exc)}, 400)
    elif any(key[1] == path for key in _table):
        h._json({"error": "不支持这个请求方式"}, 405)
    elif path in _missing:
        h._json({"error": _missing[path][1], "code": "not_ready"}, 501)
    else:
        return False
    return True
