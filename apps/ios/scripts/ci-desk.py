"""Run one iPhone per job. Use 'home stop deny' on the base, add 'paper plan' with the gold UI.

python3 apps/ios/scripts/ci-desk.py home stop deny paper plan
Use --walk only on the CI checkout with .github/walk.sh, RUNNER_TEMP and WHAT.
"""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys


IOS = Path(__file__).resolve().parents[1]
CASES = {
    "home": ("testSampleHome", "sample-home", "sample-chat"),
    "stop": ("testStopRunningTurn", "stop-before", "stop-after"),
    "deny": ("testDenyDiskApproval", "deny-before", "deny-receipt", "deny-after"),
    "paper": ("testOpenUnreadPaper", "paper-document", "paper-actions"),
    "plan": ("testPlanFromHome", "plan-added", "plan-sent"),
}


def filters(cases):
    # Bare method names select ScreenshotTour in ci-check.sh.
    return " ".join("DeskTour/" + CASES[case][0] for case in cases)


def check_results(folder, cases):
    """Read the raw XCTest log before xcbeautify, not the GitHub step summary."""
    log = folder / "walk.log"
    if not log.is_file():
        return [f"Missing {log}"]
    text = log.read_text(encoding="utf-8", errors="replace")
    results = re.findall(r"Test Case '-\[TeleplyUITests\.DeskTour (\w+)\]' (passed|failed|skipped)\b", text)
    errors = []
    for case in cases:
        method, *shots = CASES[case]
        outcomes = [status for name, status in results if name == method]
        if outcomes != ["passed"]:
            errors.append(f"DeskTour/{method}: expected one pass, got {outcomes or 'no result'}")
        for shot in shots:
            pattern = f"desk-{shot}-light-iOS*.png"
            if not any(path.stat().st_size for path in folder.glob(pattern)):
                errors.append(f"Missing or empty {pattern}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", nargs="+", choices=CASES)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--filters", action="store_true", help="print SHOT_ONLY without running Xcode")
    mode.add_argument("--walk", action="store_true", help="use the GitHub walk and its artifact staging")
    args = parser.parse_args()
    selected = filters(args.cases)
    if args.filters:
        print(selected)
        return 0

    env = dict(os.environ, SHOT_ONLY=selected)
    device = env.get("SHOT_DEVICES") or env.get("SHOT_DEVICE") or "iPhone 17 Pro Max"
    if "," in device or not device.startswith("iPhone ") or len(env.get("SHOT_RUNTIMES", "iOS-26-5").split()) != 1:
        parser.error("choose one iPhone and one runtime per job")
    command = ["bash", "apps/ios/scripts/ci-check.sh", "shots"]
    if args.walk:
        if not (IOS.parents[1] / ".github/walk.sh").is_file() or not env.get("WHAT") or not env.get("RUNNER_TEMP"):
            parser.error("--walk requires .github/walk.sh, WHAT and RUNNER_TEMP")
        command = ["bash", ".github/walk.sh"]
    print(f"SHOT_ONLY={selected}", flush=True)
    result = subprocess.run(command, cwd=IOS.parents[1], env=env)
    if result.returncode:
        return result.returncode
    errors = check_results(IOS / "build/shots", args.cases)
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
