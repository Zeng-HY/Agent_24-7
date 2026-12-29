#!/bin/bash
# One walk through the made-up computer: the tests SHOT_ONLY on the simulator SHOT_DEVICES. Its log and its pictures end in results/$WHAT.
set -euo pipefail
results="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$results"
# Every file's errors at once, not only those of the first one.
defaults write com.apple.dt.Xcode IDEBuildingContinueBuildingAfterErrors -bool YES
# The phone of the walk before this one, when a failed test left it running, would take half of the machine's memory.
xcrun simctl shutdown all 2>/dev/null || true
python3 - apps/ios/scripts/ci-check.sh "${TWICE:-0}" "${OPTIMISED:-0}" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); t = p.read_text()
def change(old, new):
    global t
    assert t.count(old) == 1, old
    t = t.replace(old, new)
# The first round falls into the minutes after the start of the simulated phone, when everything waits.
if sys.argv[2] == "1":
    change('"${tests[@]}" -collect-test-diagnostics never', '"${tests[@]}" -test-iterations 2 -collect-test-diagnostics never')
# The app as the phones get it (whole module, optimised), only with the switches of the sample left in.
if sys.argv[3] == "1":
    old = "xcodebuild build-for-testing -project Teleply.xcodeproj -scheme Teleply -configuration Debug "
    change(old, old.replace("Debug", "Release") + "'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG' ")
# The phone's own language, look and type size. Its language counts only after it was started once more.
change(''' || true  # already booted is fine
    xcrun simctl bootstatus "$udid" -b
''', ''' || true  # already booted is fine
    xcrun simctl bootstatus "$udid" -b
    case " ${SYSTEM:-} " in *" zh "*)
      xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array zh-Hans
      xcrun simctl spawn "$udid" defaults write -g AppleLocale -string zh_CN
      xcrun simctl shutdown "$udid"
      xcrun simctl bootstatus "$udid" -b ;;
    esac
    case " ${SYSTEM:-} " in *" dark "*) xcrun simctl ui "$udid" appearance dark ;; esac
    case " ${SYSTEM:-} " in *" large "*) xcrun simctl ui "$udid" content_size accessibility-large ;; esac
''')
p.write_text(t)
PY
walk() { CHECKED_ELSEWHERE=1 bash apps/ios/scripts/ci-check.sh shots 2>&1 | tee "$results/$WHAT.log"; }
status=0
walk || status=$?
# On a tired machine the tester itself may not come up. Nothing was looked at then: once more, with the app that is built already.
if [ "$status" -ne 0 ] && grep -q "Failed to initialize for UI testing" apps/ios/build/shots/walk.log 2>/dev/null; then
  echo "The tester did not come up. Once more."
  rm -rf apps/ios/build/shots-*.xcresult apps/ios/build/shots-*.xcresult.zip
  xcrun simctl shutdown all 2>/dev/null || true
  status=0
  walk || status=$?
fi
cp apps/ios/build/shots/*.png "$results/" 2>/dev/null || true
# Every step of the finger, with its time: xcbeautify leaves them out of the log above, and a crash of the compiler or the app too.
cp apps/ios/build/shots/walk.log "$results/$WHAT.steps.log" 2>/dev/null || true
exit "$status"
