#!/bin/bash
# One walk through the made-up computer: the tests SHOT_ONLY on the simulator SHOT_DEVICES. Its log and its pictures end in results/$WHAT.
set -euo pipefail
results="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$results"
# Every file's errors at once, not only those of the first one.
defaults write com.apple.dt.Xcode IDEBuildingContinueBuildingAfterErrors -bool YES
# The phone of the walk before this one, when a failed test left it running, would take half of the machine's memory.
xcrun simctl shutdown all 2>/dev/null || true
if [ -f "$RUNNER_TEMP/products/products.tar" ]; then
  mkdir -p apps/ios/build/dd/Build
  tar -xf "$RUNNER_TEMP/products/products.tar" -C apps/ios/build/dd/Build
fi
# A film of the walk (FILM=1): begun when the phone stands ready, ended before it is shut down.
film_start() {
  [ "${FILM:-0}" = 1 ] || return 0
  # Bash starts background commands with SIGINT ignored. Restore it before exec.
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("xcrun", sys.argv[1:])' \
    xcrun simctl io "$1" recordVideo --codec=h264 --force "$RESULTS/film.mp4" > "$RESULTS/film.log" 2>&1 &
  echo $! > "$RESULTS/film.pid"
  for _ in $(seq 40); do grep -iq 'recording started' "$RESULTS/film.log" && break; sleep 0.5; done
  python3 -c 'import time; print("FILM begins %.3f" % time.time())' > "$RESULTS/film.begin.txt"
}
film_stop() {
  [ -f "$RESULTS/film.pid" ] || return 0
  local pid state; pid=$(cat "$RESULTS/film.pid"); rm -f "$RESULTS/film.pid"
  kill -INT "$pid" 2>/dev/null || true
  for _ in $(seq 60); do
    state=$(ps -o stat= -p "$pid" 2>/dev/null || true)
    case "$state" in ""|Z*) break ;; esac
    sleep 0.5
  done
  ls -lh "$RESULTS"/film.* || true
}
# What the system says about the page in the share sheet. Two minutes at most.
share_log() {
  case "$WHAT" in share*) ;; *) return 0 ;; esac
  local one two n=0
  xcrun simctl spawn "$1" log show --last 25m --style compact \
    --predicate 'process == "TeleplyShare" AND (messageType == error OR messageType == fault)' > "$RESULTS/share-log.txt" 2>&1 &
  one=$!
  sudo log show --last 25m --style compact --predicate 'eventMessage CONTAINS "TeleplyShare" AND eventMessage CONTAINS "deny"' \
    > "$RESULTS/share-sandbox.txt" 2>&1 &
  two=$!
  while [ "$n" -lt 120 ] && { kill -0 "$one" 2>/dev/null || sudo kill -0 "$two" 2>/dev/null; }; do sleep 1; n=$((n + 1)); done
  sudo kill -KILL "$one" "$two" 2>/dev/null || true
}
# Which changes SwiftUI did not tell the app of: from one frame to the next it runs each onChange twice at most (12-30). And whatever else
# it had to complain about. A minute and a half at most.
left_out() {
  local one n=0
  xcrun simctl spawn "$1" log show --last 80m --style compact \
    --predicate 'process == "Teleply" AND (subsystem == "com.apple.runtime-issues" OR eventMessage CONTAINS "per frame" OR eventMessage CONTAINS "cycling between" OR eventMessage CONTAINS "during view update" OR eventMessage CONTAINS "AttributeGraph: cycle")' \
    > "$RESULTS/left-out.txt" 2>&1 &
  one=$!
  while [ "$n" -lt 90 ] && kill -0 "$one" 2>/dev/null; do sleep 1; n=$((n + 1)); done
  kill -KILL "$one" 2>/dev/null || true
}
# What the system says about its photo picker (12-30: on a phone that had just been started none came). A minute and a half at most.
photos_log() {
  case "$WHAT" in photos*) ;; *) return 0 ;; esac
  local one n=0
  xcrun simctl spawn "$1" log show --last 60m --style compact \
    --predicate '(process == "Teleply" AND (eventMessage CONTAINS[c] "picker" OR eventMessage CONTAINS[c] "attempt to present" OR eventMessage CONTAINS[c] "presentation" OR category CONTAINS[c] "picker" OR eventMessage CONTAINS[c] "viewservice")) OR ((process CONTAINS[c] "photospicker" OR process CONTAINS[c] "photosui") AND (messageType == error OR messageType == fault))' \
    > "$RESULTS/photos-log.txt" 2>&1 &
  one=$!
  while [ "$n" -lt 90 ] && kill -0 "$one" 2>/dev/null; do sleep 1; n=$((n + 1)); done
  kill -KILL "$one" 2>/dev/null || true
}
# One that must not hold up everything else: it gets a minute and a half.
soon() {
  "$@" >/dev/null 2>&1 &
  local pid=$! n=0
  while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 90 ]; do sleep 1; n=$((n + 1)); done
  if kill -0 "$pid" 2>/dev/null; then echo "Given up after 90 s: $*"; kill -KILL "$pid" 2>/dev/null || true; fi
  wait "$pid" 2>/dev/null || true
}
# Starts the phone, in its own language: that counts only after it was started once more. One that does not come up (12-30: "Waiting on
# System App" for an hour and a quarter) is started again, and from the second time on as a new one.
up() {
  local pid n hung=0
  for _ in 1 2 3 4 5 6; do
    xcrun simctl bootstatus "$1" -b &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 600 ]; do sleep 2; n=$((n + 2)); done
    if kill -0 "$pid" 2>/dev/null; then
      hung=$((hung + 1))
      echo "The phone did not come up in ten minutes, time $hung."
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      soon xcrun simctl shutdown "$1"
      if [ "$hung" -ge 2 ]; then soon xcrun simctl erase "$1"; fi
      continue
    fi
    if ! wait "$pid"; then sleep 5; continue; fi
    case " ${SYSTEM:-} " in
      *" zh "*) if [ "$(xcrun simctl spawn "$1" defaults read -g AppleLocale 2>/dev/null || true)" = zh_CN ]; then return 0; fi ;;
      *) return 0 ;;
    esac
    xcrun simctl spawn "$1" defaults write -g AppleLanguages -array zh-Hans
    xcrun simctl spawn "$1" defaults write -g AppleLocale -string zh_CN
    xcrun simctl shutdown "$1"
  done
  return 1
}
# What the phone does by itself after its first start (widgets, health, news, photos) and whoever carries the system's log only get what the
# walk leaves over. On the Intel machines they took more than half of it, and the app stood still for many seconds (12-29).
calm() {
  while sleep 4; do
    ps -Ao pid=,nice=,comm= | awk '$2 < 19' | grep -E '/(diagnosticd|apsd|[A-Za-z0-9]*Widget[A-Za-z0-9]*|BackgroundShortcutRunner|FitnessIntelligence[A-Za-z]*|mediaanalysisd|photoanalysisd|healthd|finhealthd|healthappd|ReportCrash|NewsToday[0-9]*|dasd|mobileassetd|bird|cloudd|CacheDelete[A-Za-z]*|spotlightknowledged|searchd|suggestd|intelligence[a-z]*|knowledge[a-z-]*|modelcatalogd|generativeexperiencesd|siriinferenced|assistantd|proactived|triald|homed|passd|gamed|remindd|calaccessd|dataaccessd|newsd|weatherd|appstored|itunesstored|familycircled|nsurlsessiond|iconservicesagent|provjob[0-9]*|sysmond|mds|mds_stores|mdworker_shared)$' \
      | awk '{print $1}' | xargs -n 24 sudo renice 19 -p >/dev/null 2>&1 || true
  done
}
# In the first minutes everything on the phone wants to run at once. The walk begins when that is over, or after three minutes.
quiet() {
  local n=0 sum=0
  while [ "$n" -lt 36 ]; do
    sum=$(ps -Ao pcpu= | awk '{s += $1} END {print int(s)}')
    [ "$sum" -ge 120 ] || break
    sleep 5; n=$((n + 1))
  done
  echo "Quiet after $((n * 5)) s: $sum %"
}
export -f film_start film_stop soon up share_log left_out photos_log quiet
export RESULTS="$results"
python3 - apps/ios/scripts/ci-check.sh "${TWICE:-0}" "${OPTIMISED:-0}" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1]); t = p.read_text()
def change(old, new):
    global t
    assert t.count(old) == 1, old
    t = t.replace(old, new)
# The first round falls into the minutes after the start of the simulated phone, when everything waits.
# Otherwise a test that fails is tried once more: these machines stand still for up to two minutes, and the whole walk would have to be
# asked for again. The first failure stays in the log and is read.
change('"${tests[@]}" -collect-test-diagnostics never',
       '"${tests[@]}" ' + ("" if sys.argv[2] == "1" else "-retry-tests-on-failure ") + '-test-iterations 2 -collect-test-diagnostics never '
       # A machine that hung in the middle of a test held the whole walk until its hour and a half were over (12-30).
       '-test-timeouts-enabled YES -default-test-execution-time-allowance 1500 -maximum-test-execution-time-allowance 1500')
# The app as the phones get it (whole module, optimised), only with the switches of the sample left in.
if sys.argv[3] == "1":
    old = "xcodebuild build-for-testing -project Teleply.xcodeproj -scheme Teleply -configuration Debug "
    change(old, old.replace("Debug", "Release") + "'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG' ")
# Built already, once for all walks on such a machine.
change("\nxcodebuild build-for-testing -project", "\nls build/dd/Build/Products/*.xctestrun 2>/dev/null || xcodebuild build-for-testing -project")
# On a phone that has just been started once more these two never came back (12-29).
for verb in ("launch", "terminate"):
    change(f'xcrun simctl {verb} "$udid" com.apple.Preferences >/dev/null || true', f'soon xcrun simctl {verb} "$udid" com.apple.Preferences')
# The phone's own language, look and type size.
change(''' || true  # already booted is fine
    xcrun simctl bootstatus "$udid" -b
''', ''' || true  # already booted is fine
    up "$udid"
    case " ${SYSTEM:-} " in *" dark "*) xcrun simctl ui "$udid" appearance dark ;; esac
    case " ${SYSTEM:-} " in *" large "*) xcrun simctl ui "$udid" content_size accessibility-large ;; esac
''')
change('    TEST_RUNNER_SHOTS_DIR="$IOS_DIR/build/shots" xcodebuild test-without-building \\\n',
       '    quiet\n    film_start "$udid"\n    TEST_RUNNER_SHOTS_DIR="$IOS_DIR/build/shots" xcodebuild test-without-building \\\n')
change('    xcrun simctl shutdown "$udid" || true\n  done\ndone\n', '    film_stop\n    share_log "$udid"\n    left_out "$udid"\n    photos_log "$udid"\n    xcrun simctl shutdown "$udid" || true\n  done\ndone\n')
p.write_text(t)
PY
# Whenever the walk stands still: what the machine does. Where the app itself stands is in stalls.txt (Platform/Stalls.swift).
watch_walk() {
  local log=apps/ios/build/shots/walk.log n=0 old=0 size=0 quiet=0
  while sleep 3; do
    [ -f "$log" ] || continue
    size=$(stat -f %z "$log" 2>/dev/null) || continue
    if [ "$size" != "$old" ]; then
      old=$size; quiet=0
      # Kept as they come: a walk that is ended early leaves something too.
      cp apps/ios/build/shots/*.png apps/ios/build/shots/stalls*.txt "$results/" 2>/dev/null || true
      cp "$log" "$results/$WHAT.steps.log" 2>/dev/null || true
      continue
    fi
    quiet=$((quiet + 3))
    if [ "$quiet" -ge 9 ] && [ "$n" -lt 12 ]; then
      n=$((n + 1)); quiet=0
      { date -u; tail -n 1 "$log"; uptime; sysctl -n vm.swapusage; ps -Ao pid,nice,pcpu,etime,comm -r | head -n 14; } > "$results/still-$n.txt" 2>&1 || true
    fi
  done
}
# The page in the share sheet may use about 120 MB on a phone: what it uses here, whenever that has changed. And what it notes down
# for 诊断记录, whenever there is more of it.
watch_share() {
  local pid now old="" said="" file
  while sleep 2; do
    for file in "$HOME"/Library/Developer/CoreSimulator/Devices/*/data/Containers/Shared/AppGroup/*/Share/notes.txt; do
      [ -f "$file" ] || continue
      now=$(md5 -q "$file" 2>/dev/null || true)
      case "$said" in *"$now"*) ;; *) said="$said $now"; { echo "== $(date -u +%H:%M:%S)"; cat "$file"; echo; } >> "$results/share-notes.txt" ;; esac
    done
    pid=$(pgrep -x TeleplyShare | head -n 1 || true)
    [ -n "$pid" ] || continue
    now=$(sudo footprint -p "$pid" 2>/dev/null | grep -m 1 -oE 'Footprint: [0-9.]+ [KMG]B' || true)
    if [ -n "$now" ] && [ "$now" != "$old" ]; then old=$now; echo "$(date -u +%H:%M:%S) $pid $now" >> "$results/share-memory.txt"; fi
  done
}
walk() { CHECKED_ELSEWHERE=1 bash apps/ios/scripts/ci-check.sh shots 2>&1 | tee "$results/$WHAT.log"; }
status=0
watch_walk &
watcher=$!
watch_share &
sharer=$!
calm &
calmer=$!
walk || status=$?
film_stop
[ "$status" -eq 0 ] || { share_log booted; left_out booted; photos_log booted; }
# On a tired machine the tester itself may not come up. Nothing was looked at then: once more, with the app that is built already.
if [ "$status" -ne 0 ] && grep -q "Failed to initialize for UI testing\|never finished bootstrapping" apps/ios/build/shots/walk.log 2>/dev/null; then
  echo "The tester did not come up. Once more."
  rm -rf apps/ios/build/shots-*.xcresult apps/ios/build/shots-*.xcresult.zip
  xcrun simctl shutdown all 2>/dev/null || true
  status=0
  walk || status=$?
fi
# A phone that runs, and the tester does not know it (12-30, iOS 27.2): first its list is read anew, then another phone is taken.
for again in list phone; do
  if [ "$status" -eq 0 ] || ! grep -q "Unable to find a device matching" apps/ios/build/shots/walk.log 2>/dev/null; then break; fi
  echo "The tester does not know this phone. Once more, another $again."
  film_stop
  rm -rf apps/ios/build/shots-*.xcresult apps/ios/build/shots-*.xcresult.zip
  xcrun simctl shutdown all 2>/dev/null || true
  if [ "$again" = list ]; then
    sudo killall -9 com.apple.CoreSimulator.CoreSimulatorService 2>/dev/null || true
    sleep 15
  else
    case "${SHOT_RUNTIMES:-}" in iOS-27*) export SHOT_RUNTIMES=iOS-27-0 ;; esac
  fi
  status=0
  walk || status=$?
done
film_stop
kill "$watcher" "$sharer" "$calmer" 2>/dev/null || true
sudo chown -R "$(id -un)" "$results" 2>/dev/null || true
cp apps/ios/build/shots/*.png "$results/" 2>/dev/null || true
cp apps/ios/build/shots/stalls*.txt "$results/" 2>/dev/null || true
# Every step of the finger, with its time: xcbeautify leaves them out of the log above, and a crash of the compiler or the app too.
cp apps/ios/build/shots/walk.log "$results/$WHAT.steps.log" 2>/dev/null || true
# Why the app ended, if it did: the machine writes that down, but takes its time.
if grep -q "is not running\|unexpected termination\|crashed" "$results/$WHAT.steps.log" 2>/dev/null; then
  for _ in $(seq 20); do ls "$HOME"/Library/Logs/DiagnosticReports/Teleply* >/dev/null 2>&1 && break; sleep 3; done
fi
for report in "$HOME"/Library/Logs/DiagnosticReports/Teleply* "$HOME"/Library/Logs/DiagnosticReports/Retired/Teleply*; do
  if [ -f "$report" ]; then cp "$report" "$results/end-$(basename "$report" | tr ' ' '_').txt" || true; fi
done
exit "$status"
