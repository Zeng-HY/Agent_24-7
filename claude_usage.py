"""Normalize Claude Code quota windows and prefer its local usage snapshot."""
from copy import deepcopy
from datetime import datetime
from functools import lru_cache
import json
import math
from pathlib import Path
import threading
import time

CACHE_FILE = Path.home() / ".claude.json"
FRESH_MS = 10 * 60 * 1000
STALE_MS = 6 * 60 * 60 * 1000
PROBE_GAP_SECONDS = 300
UNAVAILABLE = "这会儿读不到 Claude 的用量，请稍后再试"
_last_probe = [None]
_probe_lock = threading.Lock()


def _percent(value):
    if type(value) not in (int, float) or (type(value) is float and not math.isfinite(value)):
        return None
    return int(max(0, min(100, value)) + 0.5)


def _window(row, kind, minutes, name, label, used):
    stamp, reset_text = None, ""
    try:
        dt = datetime.fromisoformat(row["resets_at"].replace("Z", "+00:00")).astimezone()
        stamp = int(dt.timestamp())
        prefix = f"{dt.month}月{dt.day}日 " if stamp - time.time() > 86400 else ""
        reset_text = prefix + dt.strftime("%H:%M")
    except (KeyError, AttributeError, TypeError, ValueError, OverflowError, OSError):
        pass
    severity = row.get("severity")
    return dict(kind=kind, minutes=minutes, name=name, label=label, used_percent=used,
                resets_at=stamp, resets_text=reset_text, active=row.get("is_active") is not False,
                severity=severity if severity in ("warning", "critical") else "normal")


def _weekly_name(label, scope):
    if label == "weekly_all":
        return "每周（全部模型）"
    if isinstance(scope, dict):
        for key in ("model", "surface"):
            item = scope.get(key)
            name = item.get("display_name") if isinstance(item, dict) else None
            if isinstance(name, str) and name:
                return f"每周（{name[:40]}）"
    return "每周"


def windows_from(util) -> list[dict]:
    if not isinstance(util, dict):
        return []
    windows = []
    limits = util.get("limits")
    if isinstance(limits, list) and limits:
        for row in limits:
            if not isinstance(row, dict):
                continue
            used = _percent(row.get("percent_precise"))
            if used is None:
                used = _percent(row.get("percent"))
            if used is None:
                continue
            label = row.get("kind") if isinstance(row.get("kind"), str) else ""
            group = row.get("group")
            if group in ("five_hour", "session") or label.startswith(("five_hour", "session")):
                spec = "5h", 300, "5 小时"
            elif group == "weekly" or label.startswith("weekly"):
                spec = "weekly", 10080, _weekly_name(label, row.get("scope"))
            else:
                spec = "other", 0, label or "用量"
            windows.append(_window(row, *spec, label, used))
        return sorted(windows, key=lambda window: not window["active"])
    for key, kind, minutes, name, label in (
        ("five_hour", "5h", 300, "5 小时", "5-hour limit"),
        ("seven_day", "weekly", 10080, "每周", "Weekly limit"),
    ):
        row = util.get(key)
        if isinstance(row, dict):
            value = row.get("utilization")
            used = _percent(row.get("utilization_precise") if value is None else value)
            windows.append(_window({"resets_at": row.get("resets_at")}, kind, minutes, name, label, used or 0))
    return windows


def extra_from(obj) -> dict | None:
    extra = obj.get("extra_usage") if isinstance(obj, dict) else None
    if isinstance(extra, dict):
        return dict(enabled=bool(extra.get("is_enabled")), used_percent=_percent(extra.get("utilization")))
    return None


def from_get_usage(raw) -> dict:
    util = raw.get("rate_limits")
    windows = windows_from(util)
    return dict(source="backend", windows=windows,
                text=" · ".join(f"{w['name']} {w['used_percent']}%" for w in windows if w["active"]),
                extra_usage=extra_from(util) or extra_from(raw),
                subscription_type=raw.get("subscription_type") or "", minimized=False)


@lru_cache(maxsize=1)
def _snapshot(path, mtime_ns, size):
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    entry = data.get("cachedUsageUtilization") if isinstance(data, dict) else None
    if not isinstance(entry, dict) or type(entry.get("fetchedAtMs")) is not int:
        return None
    account = data.get("oauthAccount")
    current = account.get("accountUuid") if isinstance(account, dict) else None
    owner = entry.get("accountUuid")
    if isinstance(current, str) and current and isinstance(owner, str) and owner and current != owner:
        return None
    result = from_get_usage({"rate_limits": entry.get("utilization")})
    if result["windows"]:
        return dict(result, source="cache", available=True, as_of=entry["fetchedAtMs"])
    return None


def from_cache(path: Path | None = None, now_ms: int | None = None) -> dict | None:
    path = path or CACHE_FILE
    try:
        stat = path.stat()
    except OSError:
        return None
    snapshot = _snapshot(path, stat.st_mtime_ns, stat.st_size)
    now = int(time.time() * 1000) if now_ms is None else now_ms
    if snapshot and -60000 <= now - snapshot["as_of"] <= STALE_MS:
        return deepcopy(snapshot)
    return None


def read(svc, live: bool) -> dict:
    now = int(time.time() * 1000)
    cached = from_cache(now_ms=now)
    if cached and not live and now - cached["as_of"] <= FRESH_MS:
        return cached
    sdk = getattr(svc, "claude_sdk", None)
    if sdk is not None:
        with _probe_lock:
            tick = time.monotonic()
            probe = live or _last_probe[0] is None or tick - _last_probe[0] >= PROBE_GAP_SECONDS
            if probe:
                _last_probe[0] = tick
        if probe:
            try:
                usage = sdk.probe_usage(live=live)
                if usage.get("available"):
                    return usage
            except Exception:
                pass
            cached = from_cache() or cached
    if cached:
        return cached
    desktop = getattr(svc, "desktop", None)
    if desktop is not None:
        import usage_limits
        try:
            return desktop.run(usage_limits.claude_window, desktop, timeout=10)
        except Exception:
            pass
    return {"available": False, "reason": UNAVAILABLE}
