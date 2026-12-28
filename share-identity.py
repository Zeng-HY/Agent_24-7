"""Register only Teleply's share extension if the verified app family is present."""
import json
import subprocess
import sys


def apple(*args):
    proc = subprocess.run(["app-store-connect", *args, "--json"], capture_output=True, text=True, timeout=50)
    if proc.returncode:
        failure = proc.stderr + proc.stdout
        reason = next((code for code in ("403", "401", "409", "not authorized", "forbidden", "unrecognized arguments", "credentials") if code in failure.lower()), "request failed")
        sys.exit("Signing check stopped: " + args[0] + " " + args[1] + " " + reason)
    for raw in [proc.stdout, proc.stderr]:
        for i, char in enumerate(raw):
            if char not in "[{":
                continue
            try:
                value = json.JSONDecoder().raw_decode(raw[i:])[0]
            except ValueError:
                continue
            if isinstance(value, list) and all(isinstance(r, dict) for r in value):
                return value
            if isinstance(value, dict) and ("id" in value or "attributes" in value):
                return [value]
    sys.exit("Could not verify Apple response for " + args[1])


def exact(identifier):
    rows = apple("bundle-ids", "list", "--bundle-id-identifier", identifier)
    matches = [row for row in rows if row.get("attributes", {}).get("identifier") == identifier]
    if len(matches) > 1:
        sys.exit("Unexpected number of bundle IDs")
    if not matches:
        return None
    row = matches[0]
    seed = row["attributes"].get("seedId")
    platform = row["attributes"].get("platform")
    if seed != "CPSVJ7235A":
        sys.exit("App ID prefix mismatch or absent, platform=" + str(platform))
    if platform not in ("IOS","UNIVERSAL"):
        sys.exit("App ID platform mismatch: " + str(platform))
    print("Verified expected team and", platform, "for", identifier)
    return row["id"]


host = "com.pocketagentdesk.teleply"
target = "com.pocketagentdesk.teleply.share"
main = exact(host)
if not main or not exact(host + ".island"):
    sys.exit("Existing identifiers not found in the expected team")
if not exact(target):
    print("Matched the existing iOS app and widget. Registering the share extension.")
    apple("bundle-ids", "create", target, "--name", "Teleply Share", "--platform", "IOS")
extension = exact(target)
if not extension:
    sys.exit("Share ID not confirmed")
print("Share ID verified:", target)
for name, key in (("main", main), ("share", extension)):
    capabilities = apple("bundle-ids", "capabilities", key)
    grouped = any(row.get("attributes", {}).get("capabilityType") == "APP_GROUPS" for row in capabilities)
    print("Verified App Groups capability for", name, grouped)
print("No certificate or profile was changed. No app was uploaded.")
