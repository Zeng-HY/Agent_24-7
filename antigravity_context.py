"""Context usage from Antigravity trajectory metadata."""
from collections import OrderedDict
import threading
import time

RUNNING_GAP = 5.0
MAX_ENTRIES = 64
USE_OFFSET = True

_cache = OrderedDict()
_lock = threading.Lock()


def extract(entries: list) -> dict:
    for entry in reversed(entries):
        try:
            metadata = entry["chatModel"]["chatStartMetadata"]["contextWindowMetadata"]
            used = int(str(metadata["estimatedTokensUsed"]))
            window = int(str(metadata["maxContextTokens"]))
        except (TypeError, ValueError, KeyError):
            continue
        if used >= 0 and window > 0:
            return {"used_tokens": used, "context_window": window,
                    "percent": round(min(used, window) / window * 100, 1),
                    "context_state": "available", "source": "language_server",
                    "window_source": "language_server"}
    return {}


def runtime_for(cid: str, version, running: bool, rpc) -> dict:
    with _lock:
        previous = _cache.get(cid)
        if previous and previous["version"] == version:
            if not running or time.monotonic() - previous["at"] < RUNNING_GAP:
                return previous["runtime"]

    body = {"cascadeId": cid, "includeMessages": False}
    if USE_OFFSET and previous and previous["count"] >= 1:
        body["generatorMetadataOffset"] = previous["count"] - 1
    try:
        reply = rpc("GetCascadeTrajectoryGeneratorMetadata", body, timeout=5.0)
    except Exception:
        with _lock:
            return _cache.get(cid, {}).get("runtime", {})

    entries = reply.get("generatorMetadata") if isinstance(reply, dict) else None
    if not isinstance(entries, list):
        entries = []
    runtime = extract(entries) or (previous or {}).get("runtime", {})
    with _lock:
        current = _cache.get(cid)
        if current is not None and current is not previous:
            return current["runtime"]
        _cache[cid] = {"version": version, "at": time.monotonic(), "runtime": runtime,
                       "count": body.get("generatorMetadataOffset", 0) + len(entries)}
        _cache.move_to_end(cid)
        if len(_cache) > MAX_ENTRIES:
            _cache.popitem(last=False)
    return runtime
