"""Report only the processing and internal beta states for a Teleply iOS build."""
import json
import os
import re
import subprocess

APP_ID = "6826968427"


def apple(*args):
    return subprocess.run(
        ["app-store-connect", *args, "--no-color"],
        stdout=subprocess.PIPE, text=True, check=True, timeout=60,
    ).stdout


def lookup(*args):
    value = json.loads(apple("builds", *args, "--json"))
    while isinstance(value, dict) and "id" not in value:
        key = next((k for k in ["data", "builds", "results", "betaBuildDetails"] if k in value), None)
        if key is None:
            break
        value = value[key]
    return value if isinstance(value, list) else [value]


def attribute(row, name):
    attrs = row.get("attributes") or row
    snake = re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()
    return attrs.get(name, attrs.get(snake))


def main():
    number = os.environ.get("TESTFLIGHT_BUILD", "")
    if not re.fullmatch(r"[1-9][0-9]{0,8}", number):
        raise SystemExit("Set TESTFLIGHT_BUILD to a numeric build number.")
    latest = apple("get-latest-testflight-build-number", APP_ID).strip().splitlines()[-1]
    if latest.isdigit():
        print("TestFlight latest number:", latest, flush=True)
    # An upload can exist before its pre-release version relationship is populated.
    rows = lookup("list", "--app-id", APP_ID)
    by_version = {}
    for row in rows:
        if isinstance(row, dict):
            version = str(attribute(row, "version"))
            if version.isdecimal():
                by_version.setdefault(version, []).append(row)
    print("TestFlight available numbers:", sorted(by_version, key=int, reverse=True)[:3], flush=True)
    if not by_version and rows and isinstance(rows[0], dict):
        print("TestFlight response fields:", sorted(rows[0].keys()), flush=True)
    builds = by_version.get(number, [])
    if len(builds) != 1:
        raise SystemExit(f"TestFlight {number} matched {len(builds)} builds.")
    build = builds[0]
    print(f"TestFlight {number} processing: {attribute(build, 'processingState')}", flush=True)
    print(f"TestFlight {number} expired: {attribute(build, 'expired')}", flush=True)
    details = lookup("beta-details", build["id"])
    if len(details) != 1 or not isinstance(details[0], dict):
        raise SystemExit("No beta details returned.")
    state = attribute(details[0], "internalBuildState")
    print(f"TestFlight {number} internal: {state}", flush=True)


if __name__ == "__main__":
    main()
