#!/bin/bash
# One walk through the made-up computer: the tests SHOT_ONLY on the simulator SHOT_DEVICES. Its log and its pictures end in results/$WHAT.
set -euo pipefail
results="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$results"
# The phone of the walk before this one, when a failed test left it running, would take half of the machine's memory.
xcrun simctl shutdown all 2>/dev/null || true
# Single tests go twice: the first round falls into the minutes after the start of the simulated phone, when everything waits.
if [ "$WHAT" = again ]; then
  python3 - apps/ios/scripts/ci-check.sh <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); t = p.read_text()
old = '"${tests[@]}" -collect-test-diagnostics never'
assert t.count(old) == 1
p.write_text(t.replace(old, '"${tests[@]}" -test-iterations 2 -collect-test-diagnostics never'))
PY
fi
status=0
CHECKED_ELSEWHERE=1 bash apps/ios/scripts/ci-check.sh shots 2>&1 | tee "$results/$WHAT.log" || status=$?
# On a tired machine the tester itself may not come up. Nothing was looked at then: once more, with the app that is built already.
if [ "$status" -ne 0 ] && grep -q "Failed to initialize for UI testing" apps/ios/build/shots/walk.log 2>/dev/null; then
  echo "The tester did not come up. Once more."
  rm -rf apps/ios/build/shots-*.xcresult apps/ios/build/shots-*.xcresult.zip
  xcrun simctl shutdown all 2>/dev/null || true
  status=0
  CHECKED_ELSEWHERE=1 bash apps/ios/scripts/ci-check.sh shots 2>&1 | tee "$results/$WHAT.log" || status=$?
fi
cp apps/ios/build/shots/*.png "$results/" 2>/dev/null || true
# Every step of the finger, with its time: xcbeautify leaves them out of the log above, and a crash of the compiler or the app too.
cp apps/ios/build/shots/walk.log "$results/$WHAT.steps.log" 2>/dev/null || true
exit "$status"
