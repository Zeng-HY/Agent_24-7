#!/bin/bash
# Builds the page of plain rows (.github/probe) and lets the simulated finger use it. What it measured: the lines with "PROBE" in the log.
set -eo pipefail
out="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$out"
source apps/ios/scripts/ci-common.sh
generate_project >/dev/null
gen=$(find "$IOS_DIR/build/tools" -type f -name xcodegen | head -n 1)
"$gen" generate --spec .github/probe/project.yml --project .github/probe
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
key, name = sys.argv[1:]
found = [d for one, all in json.load(sys.stdin)["devices"].items() for d in all if one.endswith(key) and d["name"] == name]
print(found[0]["udid"])' "$SHOT_RUNTIMES" "$SHOT_DEVICES")
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b | tail -1
xcrun simctl status_bar "$udid" override --time 9:41 || true
status=0
# PROBE_ONLY: the names of the tests that are wanted; nothing: all of them. "[finger testFinalDisc]" in the commit message: just these.
named=$(sed -n 's/.*\[finger \([A-Za-z ]*\)\].*/\1/p' <<<"$MESSAGE" | head -n 1)
if [ -n "$named" ]; then PROBE_ONLY="$named"; fi
only=()
for name in $PROBE_ONLY; do only+=("-only-testing:ProbeTests/ProbeTests/$name"); done
# Now and then the simulator's own services do not come up, and no test begins at all: then it is started anew.
for try in 1 2 3; do
  TEST_RUNNER_SHOTS_DIR="$out" xcodebuild test -project .github/probe/Probe.xcodeproj -scheme Probe -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$RUNNER_TEMP/probe" -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
    -collect-test-diagnostics never ${only[@]+"${only[@]}"} COMPILER_INDEX_STORE_ENABLE=NO 2>&1 | tee "$out/$WHAT.log" | grep -E "error:|PROBE|\*\* " || status=$?
  grep -qE "failed to initialize for UI testing|Timed out waiting for AX" "$out/$WHAT.log" || break
  echo "the simulator did not come up, try $try"
  # The first time it may only have been too busy with itself.
  if [ "$try" = 1 ]; then sleep 60; continue; fi
  xcrun simctl shutdown "$udid" || true
  xcrun simctl boot "$udid" || true
  xcrun simctl bootstatus "$udid" -b | tail -1
  sleep 60
done
grep -E "PROBE" "$out/$WHAT.log" > "$out/$WHAT.txt" || true
grep -q "TEST SUCCEEDED" "$out/$WHAT.log"
