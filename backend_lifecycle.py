"""Cooperative shutdown for Teleply's local Windows server. No HTTP shutdown endpoint."""

from __future__ import annotations

import os
import re
import secrets
import subprocess
import threading

_KEY = "TELEPLY_SERVE_EXIT"
_PREFIX = "Local\\Teleply-serve-"
_TIMEOUT_MS = 4500


def prepare(env):
    """A fresh request and acknowledgement pair belongs to one server only."""
    if os.name != "nt":
        return None
    try:
        import win32event

        name = _PREFIX + secrets.token_hex(24)
        request = win32event.CreateEvent(None, True, False, name)
        done = win32event.CreateEvent(None, True, False, name + "-released")
        # A virtual environment may interpose a python.exe launcher. Watch the actual controller.
        env[_KEY] = f"{name}:{os.getpid()}"
        return request, done
    except Exception:
        return None


def watch(server, on_exit):
    """Watch the controller's handle too, so closing the UI unexpectedly does not strand its server."""
    name, _, controller = os.environ.pop(_KEY, "").rpartition(":")
    if (
        os.name != "nt"
        or not re.fullmatch(re.escape(_PREFIX) + "[0-9a-f]{48}", name)
        or not re.fullmatch("[1-9][0-9]{0,9}", controller)
    ):
        return None
    try:
        import win32api
        import win32event
        import win32con

        request = win32event.OpenEvent(win32con.SYNCHRONIZE, False, name)
        done = win32event.OpenEvent(0x0002, False, name + "-released")
        handles = [request]
        try:
            handles.append(win32api.OpenProcess(win32con.SYNCHRONIZE, False, int(controller)))
        except Exception:
            pass
    except Exception:
        return None

    def listen():
        result = win32event.WaitForMultipleObjects(handles, False, 0xFFFFFFFF)
        if win32event.WAIT_OBJECT_0 <= result < win32event.WAIT_OBJECT_0 + len(handles):
            on_exit()
            server.shutdown()

    threading.Thread(target=listen, name="teleply-parent-watch", daemon=True).start()
    return lambda: win32event.SetEvent(done)


def stop(proc):
    """Allow the server to release its port first. Fall back only for a stuck or old server."""
    if proc is None or proc.poll() is not None:
        return
    pair = getattr(proc, "_teleply_shutdown", None)
    if isinstance(pair, tuple) and len(pair) == 2:
        try:
            import win32event

            win32event.SetEvent(pair[0])
            if win32event.WaitForSingleObject(pair[1], _TIMEOUT_MS) == win32event.WAIT_OBJECT_0:
                return
        except Exception:
            pass
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=3)
