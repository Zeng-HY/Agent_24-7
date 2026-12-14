"""Read DeepSeek platform wallets through the desktop bridge."""
from datetime import datetime
from decimal import Decimal
import re
import threading
import time

from deepseek_control import DeepSeekError

FRESH_SECONDS = 300
LIVE_GAP_SECONDS = 30
NUMBER = re.compile(r"^\d+(\.\d+)?$")
_cache = {"at": None, "result": None, "good": None}
_lock = threading.Lock()


def client_meta() -> dict:
    return {"version": "0", "locale": "zh-CN",
            "timezoneOffsetSeconds": int(datetime.now().astimezone().utcoffset().total_seconds())}


def _wallets(value):
    wallets = []
    for key, kind in (("value", "normal"), ("bonusWallets", "bonus")):
        for row in value.get(key) or []:
            if not isinstance(row, dict) or row.get("currency") not in ("CNY", "USD"):
                continue
            balance = row.get("balance")
            if not isinstance(balance, str) or not NUMBER.fullmatch(balance):
                continue
            if kind == "bonus" and Decimal(balance).is_zero():
                continue
            wallets.append({"kind": kind, "currency": row["currency"], "balance": balance})
    return wallets


def read(bridge, live: bool = False) -> dict:
    with _lock:
        gap = LIVE_GAP_SECONDS if live else FRESH_SECONDS
        if _cache["at"] is not None and time.monotonic() - _cache["at"] < gap:
            return _cache["result"]
        result = {"available": False, "source": "deepseek_platform"}
        try:
            value = bridge.client.call("account/getBalance", {"client": client_meta()})
            if value is None:
                result["reason"] = "DeepSeek 没有登录开放平台账号，读不到余额"
            elif value.get("status") != "ready":
                result["reason"] = "DeepSeek 余额暂时读不到"
            else:
                result.update(available=True, wallets=_wallets(value))
        except (DeepSeekError, OSError) as exc:
            if _cache["good"]:
                result = {**_cache["good"], "stale": True}
            else:
                result["reason"] = str(exc).partition("\n")[0].rstrip("\r")[:80]
        result.setdefault("as_of", int(time.time() * 1000))
        _cache.update(at=time.monotonic(), result=result)
        if result["available"]:
            _cache["good"] = result
        return result
