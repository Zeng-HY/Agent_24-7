"""Read just the processing and internal beta states for a Teleply iOS build."""
import json
import os
import re
import subprocess

APP_ID = "6826968427"


def lookup(*args):
    result = subprocess.run(
        ["app-store-connect", "builds", *args, "--json", "--no-color"],
        stdout=subprocess.PIPE, text=True, check=True, timeout=60,
    )
    value = json.loads(result.stdout)
    if isinstance(value, dict):
        value = value.get("data", value)
    return value if isinstance(value, list) else [value]


def attribute(row, name):
    attrs = row.get("attributes") or row
    snake = re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()
    return attrs.get(name, attrs.get(snake))


def main():
    number = os.environ.get("TESTFLIGHT_BUILD", "")
    if not re.fullmatch(r"[1-9][0-9]{0,8}", number):
        raise SystemExit("Set TESTFLIGHT_BUILD to a numeric build number.")
    matches = lookup("list", "--app-id", APP_ID, "--platform", "IOS", "--build-version-number", number)
    builds = [row for row in matches if isinstance(row, dict) and str(attribute(row, "version")) == number]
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
