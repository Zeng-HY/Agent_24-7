#!/bin/bash
# Films DeskTour/testMotionHome, testMotionBar and testMotionPage with the simulator's slow motion on and keeps the pictures in which
# something changed: how the pages move cannot be seen in single screenshots. Uses the app that the job has already compiled. The films
# themselves stay on this machine.
set -euo pipefail
results="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$results"
xcrun simctl shutdown all 2>/dev/null || true
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
key, name = sys.argv[1:]
found = [d for one, all in json.load(sys.stdin)["devices"].items() for d in all if one.endswith(key) and d["name"] == name]
print(found[0]["udid"])' "$SHOT_RUNTIMES" "$SHOT_DEVICES")
xcrun simctl bootstatus "$udid" -b
# What the Simulator app does for Debug, Slow Animations.
xcrun simctl spawn "$udid" notifyutil -s com.apple.UIKit.SimulatorSlowMotionAnimationState 1 || true
xcrun simctl spawn "$udid" notifyutil -p com.apple.UIKit.SimulatorSlowMotionAnimationState || true
run=$(ls apps/ios/build/dd/Build/Products/*.xctestrun | head -n 1)
status=0
# One film for each: on a slow machine a long one breaks off half way, and everything after that would be missing.
for part in Home Bar Page; do
  film="$RUNNER_TEMP/motion-$part.mp4"
  xcrun simctl io "$udid" recordVideo --codec=h264 --force "$film" &
  camera=$!
  sleep 2
  xcodebuild test-without-building -xctestrun "$run" -destination "platform=iOS Simulator,id=$udid" -parallel-testing-enabled NO \
    -only-testing:"TeleplyUITests/DeskTour/testMotion$part" 2>&1 | tee -a "$results/$WHAT.log" || status=$?
  kill -INT "$camera" || true
  wait "$camera" || true
  swift .github/frames.swift "$film" "$results" 5 330 "$part" 2>&1 | tail -3 | tee -a "$results/$WHAT.log" || true
done
exit "$status"
