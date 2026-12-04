"""Approve in the user's browser, then atomically replace the shared device binding."""
import re
import secrets
import socket
import subprocess
import sys
import time

from relay_desktop import ORIGIN, api
from relay_vault import save


def rebind():
    key = secrets.token_urlsafe(32)
    request = api(ORIGIN, "/device-auth/start", {"label": socket.gethostname()}, key)
    ident = request.get("id", "")
    if not re.fullmatch("[0-9a-f]{32}", ident):
        raise ValueError("Invalid device authorization response")
    subprocess.run(["/usr/bin/open", ORIGIN + "/account?authorize=" + ident], check=True)
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        time.sleep(2)
        result = api(ORIGIN, "/device-auth/poll", {"id": ident}, key)
        if result.get("approved"):
            device = result.get("device", "")
            if not re.fullmatch("[0-9a-f]{32}", device):
                raise ValueError("Invalid approved device")
            save({"origin": ORIGIN, "key": key, "device": device})
            return
    raise TimeoutError("Device authorization expired")


if __name__ == "__main__":
    try:
        rebind()
    except Exception as error:
        # Never put a device credential, authorization URL or server response in the log.
        print("Device binding failed:", type(error).__name__, file=sys.stderr)
        sys.exit(1)
