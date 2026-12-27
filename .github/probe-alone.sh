#!/bin/bash
# The page with the real list code plays its steps by itself (-auto) and writes down where every row stood in every frame; the page "glue" asks
# what a scroll view does by itself. Nobody touches it: a test that looks at the page stops it for half a second at a time, and the
# simulators of iOS 27 hang as soon as one does.
set -eo pipefail
out="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$out"
source apps/ios/scripts/ci-common.sh
generate_project >/dev/null
gen=$(find "$IOS_DIR/build/tools" -type f -name xcodegen | head -n 1)
"$gen" generate --spec .github/probe/project.yml --project .github/probe
xcodebuild build -project .github/probe/Probe.xcodeproj -scheme Probe -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$RUNNER_TEMP/probe" COMPILER_INDEX_STORE_ENABLE=NO ARCHS="$(uname -m)" 2>&1 | tee "$out/$WHAT.log" | grep -E "error:|\*\* " || true
grep -q "BUILD SUCCEEDED" "$out/$WHAT.log"
app="$RUNNER_TEMP/probe/Build/Products/Debug-iphonesimulator/Probe.app"
missed=0
# "[only talk glue]" in the commit message: just these; nothing: all of them.
only=$(sed -n 's/.*\[only \([a-z ]*\)\].*/\1/p' <<<"$MESSAGE" | head -n 1)
for runtime in $SHOT_RUNTIMES; do
  udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
key, name = sys.argv[1:]
found = [d for one, all in json.load(sys.stdin)["devices"].items() for d in all if one.endswith(key) and d["name"] == name]
print(found[0]["udid"] if found else "")' "$runtime" "$SHOT_DEVICES")
  if [ -z "$udid" ]; then echo "no $SHOT_DEVICES on $runtime" | tee -a "$out/$WHAT.log"; missed=$((missed + 1)); continue; fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl bootstatus "$udid" -b | tail -1
  # A simulator that has just started is busy with itself for a while.
  sleep 20
  xcrun simctl install "$udid" "$app"
  # Nothing in the loop may read the list of steps instead of the loop itself.
  while read -r suite away rows title; do
    if [ -n "$only" ] && [[ " $only " != *" $suite "* ]]; then continue; fi
    page=final
    case "$suite" in glue | menu | talk) page=$suite ;; esac
    # The one before must be gone first, or its last word would count for this one.
    xcrun simctl terminate "$udid" probe.teleply.Probe </dev/null >/dev/null 2>&1 || true
    rm -f "$out/done"
    # Now and then the simulator's home screen falls over, and nothing can be opened any more: then it is started anew.
    for try in 1 2 3; do
      if SIMCTL_CHILD_SHOTS_DIR="$out" xcrun simctl launch --terminate-running-process "$udid" probe.teleply.Probe \
        -page "$page" -title "${runtime#iOS-} $title" -auto "$suite" -away "$away" -rows "$rows" </dev/null >"$out/launch" 2>&1; then
        cat "$out/launch" >>"$out/$WHAT.log"
        break
      fi
      cat "$out/launch" >>"$out/$WHAT.log"
      xcrun simctl shutdown "$udid" </dev/null >/dev/null 2>&1 || true
      xcrun simctl boot "$udid" </dev/null >/dev/null 2>&1 || true
      xcrun simctl bootstatus "$udid" -b </dev/null | tail -1
      sleep 20
    done
    n=0
    while [ ! -f "$out/done" ] && [ "$n" -lt 330 ]; do
      sleep 1; n=$((n + 1))
      # What comes to the screen can only be photographed.
      if [ "$suite" = menu ] && [ $((n % 4)) -eq 0 ]; then xcrun simctl io "$udid" screenshot "$out/$runtime-menu-$n.png" </dev/null >/dev/null 2>&1 || true; fi
      # It fell over: no need to wait any longer. (No grep -q behind a pipe: it ends the pipe early, and with pipefail that looks like a no.)
      if [ $((n % 10)) -eq 0 ]; then
        all=$(xcrun simctl spawn "$udid" launchctl list </dev/null 2>/dev/null || true)
        if [ "${#all}" -gt 500 ] && [[ "$all" != *probe.teleply* ]]; then break; fi
      fi
    done
    if [ ! -f "$out/done" ]; then echo "error: not done after $n s: $runtime $title" | tee -a "$out/$WHAT.log"; missed=$((missed + 1)); fi
    xcrun simctl io "$udid" screenshot "$out/$runtime-$suite-$away.png" </dev/null >/dev/null 2>&1 || true
  done <<'STEPS'
live 0 0 live
held 520 0 held
unfold 0 0 unfold at the end
unfold 74 0 unfold near the end
unfold 520 0 unfold in the middle
cover 0 0 cover at the end
cover 130 0 cover while held
disc 0 0 disc
stale 0 0 after its own glides
gaps 0 0 a little above the end
quick 0 0 one after the other
small 0 5 short list
old 0 9 short list on old ground
computer 0 0 another computer
more 0 0 further lines
more 520 0 further lines in the middle
all 0 0 all and back
talk 0 0 conversation
begins 0 0 begun with a conversation
soon 0 0 opened a moment ago
glue 0 0 system
menu 0 0 menu
STEPS
  xcrun simctl shutdown "$udid" || true
done
rm -f "$out/done" "$out/launch"
[ "$missed" -eq 0 ] && [ -s "$out/final.txt" ]
