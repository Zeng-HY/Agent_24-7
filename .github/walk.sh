#!/bin/bash
# One walk through the made-up computer: the tests SHOT_ONLY on the simulator SHOT_DEVICES. Its log and its pictures end in results/$WHAT.
set -euo pipefail
results="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$results"
# The phone of the walk before this one, when a failed test left it running, would take half of the machine's memory.
xcrun simctl shutdown all 2>/dev/null || true
status=0
CHECKED_ELSEWHERE=1 bash apps/ios/scripts/ci-check.sh shots 2>&1 | tee "$results/$WHAT.log" || status=$?
cp apps/ios/build/shots/*.png "$results/" 2>/dev/null || true
# Every step of the finger, with its time: xcbeautify leaves them out of the log above, and a crash of the compiler or the app too.
cp apps/ios/build/shots/walk.log "$results/$WHAT.steps.log" 2>/dev/null || true
exit "$status"
