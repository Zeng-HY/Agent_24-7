#!/bin/bash
# ios-native-check. "compile" (default): TeleplyCore tests plus a simulator build, to catch compile errors fast.
# "shots": the same, then the screenshot tour on each simulator runtime in SHOT_RUNTIMES (default iOS 26.5;
# add iOS-27-1 at the end of a phase) and on each device in SHOT_DEVICES (default a 6.9-inch iPhone, the size App
# Store Connect asks for; an iPad mini gives the iPad pictures). Pictures land in build/shots.zip. A failed test does
# not wait for the simulator's diagnostics (they took 10 minutes in build 6adede40).
set -euo pipefail
source "$(dirname "$0")/ci-common.sh"

MODE="${1:-compile}"
# iOS 26.5 by default: on this Xcode 27.1 image the 27.1 runtime only supports the foldable iPhone Duo, whose
# side column moves the navigation bar (builds 6aded501, 6adeda5d). Add iOS-27-1 at the end of a phase.
RUNTIMES="${SHOT_RUNTIMES:-iOS-26-5}"
# The iPhone 17 Pro Max (6.9 inch, 1320 x 2868) by default: App Store screenshots must come from a 6.9-inch phone.
# iPad mini draws the iPad pictures; SHOT_DEVICES takes several devices, comma separated ("iPhone 17 Pro Max,iPad mini").
DEVICES="${SHOT_DEVICES:-${SHOT_DEVICE:-iPhone 17 Pro Max}}"
IFS=',' read -r -a DEVICE_LIST <<< "$DEVICES"
# SHOT_ONLY: some of the tour's variants, e.g. "testLight testLargestText", to save build minutes after a small fix.
ONLY_TESTS=()
for test in ${SHOT_ONLY:-}; do ONLY_TESTS+=("$test"); done

cd "$IOS_DIR"
mkdir -p build
# Every Chinese string in the app and the widget must have an English entry (or a reason in
# scripts/strings-allowlist.txt); it fails the build here, before the slow compile.
# CHECKED_ELSEWHERE=1: another job of the same run looks at the strings and runs the core tests, so that a failure there
# costs no pictures.
CHECKED_ELSEWHERE="${CHECKED_ELSEWHERE:-}"
[ -n "$CHECKED_ELSEWHERE" ] || python3 scripts/check-strings.py
generate_project
# The widget extension cannot read the app's Assets.xcassets, so its copies of the marks and colours must stay
# identical to the app's (handoff 5.4); editing one side only fails here instead of drifting silently.
compare_island_assets() {
  local app="$IOS_DIR/Teleply/Resources/Assets.xcassets" ext="$IOS_DIR/TeleplyIslandWidget/Assets.xcassets" name
  for name in ClaudeMark.imageset CodexMark.imageset DeepSeekMark.imageset TeleplyMark.imageset ClaudeTint.colorset CodexTint.colorset \
              DeepSeekTint.colorset AskGo.colorset Success.colorset Danger.colorset Muted.colorset Ink.colorset \
              CardBackground.colorset CardForeground.colorset; do
    diff -r "$app/$name" "$ext/$name" >/dev/null || { echo "island asset copy differs from the app's: $name" >&2; exit 1; }
  done
}
compare_island_assets
[ -n "$CHECKED_ELSEWHERE" ] || swift test --package-path TeleplyCore

# The simulator runs what the machine itself is (Codemagic's is an M2, some of GitHub's free ones are Intel); both architectures
# doubled the compile.
if [ "$MODE" = compile ]; then
  xcodebuild build -project Teleply.xcodeproj -scheme Teleply -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd \
    COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO ARCHS="$(uname -m)" | xcbeautify
  exit 0
fi

# Keep each result bundle for the artifacts even when a test fails.
pack_results() {
  for bundle in build/shots-*.xcresult; do
    [ -d "$bundle" ] && ditto -c -k --keepParent "$bundle" "$bundle.zip"
  done
  [ -d build/shots ] && (cd build && zip -qr shots.zip shots)
  return 0
}
trap pack_results EXIT

# The UDID of an available simulator on runtime $1 whose name $2 asks for. iPhone: $2 as the machine has it, or made
# new when the runtime supports it; another 6.9-inch phone (a Pro Max, newest first), had or made; else, as before,
# an ordinary phone with a warning that the pictures are not the App Store size. Build #4 showed that a fixed
# "iPhone 17" is refused on iOS 27.1 ("Incompatible device"). iPad: $2, any 13-inch iPad when $2 asks for one
# (iPad Pro 13… / iPad Air 13…), else an iPad mini, else any iPad.
pick_device() {
  python3 - "$1" "$2" <<'PY'
import json, re, subprocess, sys
key, preferred = sys.argv[1], sys.argv[2]
runtime_id = "com.apple.CoreSimulator.SimRuntime." + key
def simctl(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", *args, "-j"]))
# An ordinary phone first, newest number first ("iPhone 18" before "iPhone 17"); a foldable such as
# "iPhone Duo" last, since its side column narrows the safe area (build 6adec604).
def rank(name):
    plain = re.fullmatch(r"iPhone (\d+)", name)
    if plain: return (0, -int(plain.group(1)))
    return (2, 0) if re.search(r"Duo|Fold", name) else (1, 0)
# A 6.9-inch phone, whose screenshots App Store Connect takes: a Pro Max, newest number first.
def pro_max(name):
    found = re.fullmatch(r"iPhone (\d+) Pro Max", name)
    return -int(found.group(1)) if found else None
phones = sorted((d for d in simctl("devices", "available")["devices"].get(runtime_id, []) if d["name"].startswith("iPhone")), key=lambda d: rank(d["name"]))
sys.stderr.write("iPhone simulators on %s: %s\n" % (key, ", ".join(d["name"] for d in phones)))
runtimes = simctl("runtimes")["runtimes"]
types = next((r.get("supportedDeviceTypes", []) for r in runtimes if r["identifier"] == runtime_id), [])
kinds = sorted((t for t in types if t["name"].startswith("iPhone")), key=lambda t: rank(t["name"]))
sys.stderr.write("iPhone types %s supports: %s\n" % (key, ", ".join(t["name"] for t in kinds)))
def use(device, why):
    sys.stderr.write("Using simulator %s (%s) on %s: %s\n" % (device["name"], device["udid"], key, why))
    print(device["udid"])
    sys.exit(0)
def make(kind, why):
    sys.stderr.write("Creating simulator %s on %s: %s\n" % (kind["name"], key, why))
    print(subprocess.check_output(["xcrun", "simctl", "create", "shots-" + key, kind["identifier"], runtime_id]).decode().strip())
    sys.exit(0)

if preferred.startswith("iPad"):
    pads = sorted((d for d in simctl("devices", "available")["devices"].get(runtime_id, []) if d["name"].startswith("iPad")), key=lambda d: d["name"])
    pad_kinds = sorted((t for t in types if t["name"].startswith("iPad")), key=lambda t: t["name"])
    sys.stderr.write("iPad simulators on %s: %s\n" % (key, ", ".join(d["name"] for d in pads)))
    sys.stderr.write("iPad types %s supports: %s\n" % (key, ", ".join(t["name"] for t in pad_kinds)))
    def use_pad(device, why):
        sys.stderr.write("Using simulator %s (%s) on %s: %s\n" % (device["name"], device["udid"], key, why))
        print(device["udid"])
        sys.exit(0)
    def make_pad(kind, why):
        sys.stderr.write("Creating simulator %s on %s: %s\n" % (kind["name"], key, why))
        print(subprocess.check_output(["xcrun", "simctl", "create", "shots-pad-" + key, kind["identifier"], runtime_id]).decode().strip())
        sys.exit(0)
    # 1. The preferred iPad, had or made.
    for device in pads:
        if device["name"] == preferred: use_pad(device, "the preferred iPad")
    for kind in pad_kinds:
        if kind["name"] == preferred: make_pad(kind, "the preferred iPad")
    # 2. A 13-inch iPad for the App Store's iPad pictures (design iOS 1.0 §2.3): the name asks for a generation this
    #    Xcode may not have ("iPad Pro 13-inch (M5)"), so any 13-inch iPad does, had or made; iPad Air 13-inch too.
    if preferred.startswith("iPad Pro 13") or preferred.startswith("iPad Air 13"):
        for device in pads:
            if "13-inch" in device["name"]: use_pad(device, "a 13-inch iPad")
        for kind in pad_kinds:
            if "13-inch" in kind["name"]: make_pad(kind, "a 13-inch iPad")
        sys.stderr.write("WARNING: no 13-inch iPad on %s; the iPad pictures are not the App Store's 13-inch size\n" % key)
    # 3. An iPad mini, had or made (its portrait window is the one to look at first).
    for device in pads:
        if device["name"].startswith("iPad mini"): use_pad(device, preferred + " is missing; an iPad mini")
    for kind in pad_kinds:
        if kind["name"].startswith("iPad mini"): make_pad(kind, preferred + " is missing; an iPad mini")
    # 4. Any iPad.
    if pads: use_pad(pads[0], "fallback")
    if pad_kinds: make_pad(pad_kinds[0], "fallback")
    sys.stderr.write("No iPad simulator for %s. Runtimes here: %s\n" % (runtime_id, ", ".join(r["identifier"] for r in runtimes)))
    sys.exit(1)

# 1. The preferred phone, had or made.
for device in phones:
    if device["name"] == preferred: use(device, "the preferred phone")
for kind in kinds:
    if kind["name"] == preferred: make(kind, "the preferred phone")
# 2. Another 6.9-inch phone, had or made.
bigger = sorted((d for d in phones if pro_max(d["name"]) is not None), key=lambda d: pro_max(d["name"]))
if bigger: use(bigger[0], preferred + " is missing; another 6.9-inch phone")
bigger_kinds = sorted((t for t in kinds if pro_max(t["name"]) is not None), key=lambda t: pro_max(t["name"]))
if bigger_kinds: make(bigger_kinds[0], preferred + " is missing; another 6.9-inch phone")
# 3. An ordinary phone, as before. An existing plain phone is used as it is. When the machine only has a foldable
# for this runtime (build 6aded501: just "iPhone Duo" on 27.1, which moves the navigation bar into a side column),
# a plain one is made below if the runtime supports any.
sys.stderr.write("WARNING: no 6.9-inch iPhone on %s; these screenshots are not the size App Store Connect asks for\n" % key)
plain_kind = next((t for t in kinds if rank(t["name"])[0] < 2), None)
if phones and (rank(phones[0]["name"])[0] < 2 or plain_kind is None):
    use(phones[0], "fallback")
if not kinds:
    sys.stderr.write("No iPhone simulator for %s. Runtimes here: %s\n" % (runtime_id, ", ".join(r["identifier"] for r in runtimes)))
    sys.exit(1)
make(kinds[0], "fallback")
PY
}

xcodebuild build-for-testing -project Teleply.xcodeproj -scheme Teleply -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd \
  COMPILER_INDEX_STORE_ENABLE=NO ARCHS="$(uname -m)" | xcbeautify
XCTESTRUN=$(ls build/dd/Build/Products/*.xctestrun | head -n 1)

# Each language owns its recorder and finishes it before shutting down the device.
record_preview() (
  set -e
  udid=$1
  lang=$2
  movie="$3/preview-$lang.mp4"
  result=$4
  log="$result-recorder.log"
  recorder=""
  finish_capture() {
    local status=$? n=0
    trap - EXIT
    set +e
    if [ -n "$recorder" ]; then
      kill -INT "$recorder" 2>/dev/null || status=1
      while kill -0 "$recorder" 2>/dev/null && [ "$n" -lt 30 ]; do
        sleep 1
        n=$((n + 1))
      done
      if kill -0 "$recorder" 2>/dev/null; then
        echo "Recorder did not finish after SIGINT: $movie" >&2
        kill -KILL "$recorder" 2>/dev/null
        status=1
      fi
      wait "$recorder" || status=1
      # A finalized movie has both media data and a movie header. Keep partial files on failure.
      python3 - "$movie" <<'PY' || status=1
from pathlib import Path
import struct, sys
path = Path(sys.argv[1])
size = path.stat().st_size
atoms = set()
quicktime = False
with path.open("rb") as movie:
    while movie.tell() < size:
        start = movie.tell()
        length, kind = struct.unpack(">I4s", movie.read(8))
        if length == 1:
            length, = struct.unpack(">Q", movie.read(8))
        end = start + length if length else size
        if end < movie.tell() or end > size:
            sys.exit("Incomplete movie atom: " + str(path))
        if kind == b"ftyp":
            quicktime = movie.read(4) == b"qt  "
        if end > movie.tell():
            atoms.add(kind)
        movie.seek(end)
if quicktime:
    path.rename(path.with_suffix(".mov"))
if not {b"moov", b"mdat"} <= atoms:
    sys.exit("Movie did not finalize: " + str(path))
PY
      cat "$log"
    fi
    xcrun simctl shutdown "$udid" || status=1
    exit "$status"
  }
  trap finish_capture EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  case "$lang" in
    zh) language=zh-Hans; locale=zh_CN; method=testPreviewChinese; warm=testWarmUpChinese ;;
    en) language=en; locale=en_US; method=testPreviewEnglish; warm=testWarmUpEnglish ;;
  esac
  xcrun simctl bootstatus "$udid" -b
  xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "$language"
  xcrun simctl spawn "$udid" defaults write -g AppleLocale -string "$locale"
  xcrun simctl shutdown "$udid"
  xcrun simctl bootstatus "$udid" -b
  saved_languages=$(xcrun simctl spawn "$udid" defaults read -g AppleLanguages)
  saved_locale=$(xcrun simctl spawn "$udid" defaults read -g AppleLocale)
  if ! [[ "$saved_languages" == *"$language"* && "$saved_locale" == "$locale" ]]; then
    echo "Simulator did not retain $language / $locale after reboot" >&2
    exit 1
  fi
  # A whole date, or the lock screen reads Saturday 1 January 2000 (build 6b0e9b89); no "Carrier" either. This
  # simctl takes the time with fractional seconds ("…09:41:00.000Z", build 6b0eb0b4) and refused "…+00:00" and
  # "…Z"; the build machines run on UTC, so a Z time still shows 9:41. The plain 9:41 stays as the last resort.
  # Set again right before filming, after the warm-up's locks and launches.
  bar=(--operatorName '' --batteryState charged --batteryLevel 100 --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4)
  fix_status_bar() {
    local stamp dated=""
    for stamp in 2026-12-08T09:41:00.000Z 2026-12-08T09:41:00Z 2026-12-08T09:41:00+0000; do
      if xcrun simctl status_bar "$udid" override --time "$stamp" "${bar[@]}"; then dated=$stamp; break; fi
    done
    echo "Status bar date: ${dated:-none, plain 9:41}"
    if [ -z "$dated" ]; then
      xcrun simctl status_bar "$udid" override --time 9:41 "${bar[@]}" ||
      xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 \
        --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4
    fi
  }
  fix_status_bar

  # Not filmed: answers iOS's one-time Live Activities question on the lock screen and clears the system's notice
  # there (PreviewRecording.warmUp). A failed warm-up is reported and the take is recorded all the same.
  if ! xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "id=$udid" \
      -parallel-testing-enabled NO "-only-testing:TeleplyUITests/PreviewRecording/$warm" \
      -collect-test-diagnostics never -resultBundlePath "$result-warmup.xcresult" | xcbeautify; then
    echo "Warm-up failed for $lang; recording anyway" >&2
  fi
  fix_status_bar

  # Bash starts background commands with SIGINT ignored. Restore it before exec.
  python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("xcrun", sys.argv[1:])' \
    xcrun simctl io "$udid" recordVideo --codec=h264 --force "$movie" >"$log" 2>&1 &
  recorder=$!
  for ((n=0; n<30; n++)); do
    kill -0 "$recorder" 2>/dev/null || break
    if grep -iq 'recording started' "$log"; then break; fi
    sleep 1
  done
  if ! kill -0 "$recorder" 2>/dev/null || ! grep -iq 'recording started' "$log"; then
    echo "Recorder did not confirm startup: $movie" >&2
    exit 1
  fi
  xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "id=$udid" \
    -parallel-testing-enabled NO "-only-testing:TeleplyUITests/PreviewRecording/$method" \
    -collect-test-diagnostics never -resultBundlePath "$result.xcresult" | xcbeautify
)

if [ "$MODE" = video ]; then
  status=0
  mkdir -p build/video
  pack_video() {
    local result
    (cd build && zip -qr video.zip video)
    for result in build/video-*.xcresult; do
      if [ -d "$result" ]; then ditto -c -k --keepParent "$result" "$result.zip"; fi
    done
  }
  trap pack_video EXIT
  for runtime in $RUNTIMES; do
    for device in "${DEVICE_LIST[@]}"; do
      udid=$(pick_device "$runtime" "$device")
      slug=$(echo "$device" | tr ' ' '-')
      folder=build/video
      if [[ "$RUNTIMES" == *" "* || "${#DEVICE_LIST[@]}" -gt 1 ]]; then
        folder="$folder/$runtime-$slug"
      fi
      mkdir -p "$folder"
      # English first: its warm-up answered both Live Activities questions in build 6b0eb0b4 while the Chinese one
      # saw no card in time, and the answer is the device's, so the Chinese take after it is asked nothing.
      for lang in en zh; do
        set +e
        record_preview "$udid" "$lang" "$folder" "build/video-$runtime-$slug-$lang"
        capture_status=$?
        set -e
        if [ "$capture_status" -ne 0 ]; then status=1; fi
      done
    done
  done
  exit "$status"
fi


rm -rf build/shots && mkdir -p build/shots
for runtime in $RUNTIMES; do
  for device in "${DEVICE_LIST[@]}"; do
    udid=$(pick_device "$runtime" "$device")
    xcrun simctl boot "$udid" 2>/dev/null || true  # already booted is fine
    xcrun simctl bootstatus "$udid" -b
    # Start a real simulator window on the hosted Intel Mac. The first
    # accessibility handshake can time out if XCUITest is its first client.
    if [[ "$(uname -m)" == "x86_64" && "${GITHUB_ACTIONS:-}" == true ]]; then
      open "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid"
      xcrun simctl bootstatus "$udid" -b
      xcrun simctl launch "$udid" com.apple.Preferences >/dev/null || true
      sleep 20
      xcrun simctl terminate "$udid" com.apple.Preferences >/dev/null || true
    fi
    if [[ "${TELEPLY_CI_FILES:-}" == 1 && "${GITHUB_ACTIONS:-}" == true ]]; then
      # Unprivileged source app on the temporary iPhone, never signed for a physical device.
      source_app="$RUNNER_TEMP/SampleFiles.app"
      mkdir -p "$source_app"
      python3 - "$source_app/Info.plist" <<'PY'
import sys,plistlib
data=dict(CFBundleName='SampleFiles',CFBundleIdentifier='com.example.teleplysimulation.localfiles',
          CFBundleDisplayName='Sample Files',CFBundleExecutable='SampleFiles',CFBundleInfoDictionaryVersion='6.0',
          CFBundlePackageType='APPL',CFBundleShortVersionString='1.0',CFBundleVersion='1',
          MinimumOSVersion='26.0',UILaunchScreen={},UIDeviceFamily=[1],LSRequiresIPhoneOS=True,
          CFBundleSupportedPlatforms=['iPhoneSimulator'],DTPlatformName='iphonesimulator',
          UIApplicationSceneManifest={'UIApplicationSupportsMultipleScenes':False,'UISceneConfigurations':{}})
with open(sys.argv[1],'wb') as f: plistlib.dump(data,f)
PY
      xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -DTELEPLY_SHARE_FIXTURE \
        -target "$(uname -m)-apple-ios26.0-simulator" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
        "$IOS_DIR/TeleplyUITests/ShareSheetTests.swift" -o "$source_app/SampleFiles"
      codesign --force --sign - "$source_app"
      xcrun simctl install "$udid" "$source_app"
      export TEST_RUNNER_TELEPLY_SHARE_FIXTURE=1
    fi
    if [[ "${TELEPLY_CI_MEDIA:-}" == 1 && "${GITHUB_ACTIONS:-}" == true ]]; then
      # The throw-away simulator has no account. Give the real system picker two offline fixtures.
      xcrun simctl io "$udid" screenshot "$RUNNER_TEMP/fixture-screen.png"
      xcrun simctl addmedia "$udid" "$IOS_DIR/Teleply/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" "$RUNNER_TEMP/fixture-screen.png"
      export TEST_RUNNER_GILT_SAMPLE_PHOTOS=1
    fi
    xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 || true
    # An iPad gets its own two pictures of the wide and the narrow layout; an iPhone runs the tour it always ran.
    tests=()
    if [ ${#ONLY_TESTS[@]} -gt 0 ]; then
      # "testLight" is one of ScreenshotTour's; "DeskTour" and "DeskTour/testHome" name their class themselves.
      for test in "${ONLY_TESTS[@]}"; do
        case "$test" in
          */* | *Tour) tests+=("-only-testing:TeleplyUITests/$test") ;;
          *) tests+=("-only-testing:TeleplyUITests/ScreenshotTour/$test") ;;
        esac
      done
    elif [[ "$device" == iPad* ]]; then
      tests=("-only-testing:TeleplyUITests/ScreenshotTour/testIPadTour"
             "-only-testing:TeleplyUITests/ScreenshotTour/testIPadRotation"
             "-only-testing:TeleplyUITests/ScreenshotTour/testIPadLandscape"
             "-only-testing:TeleplyUITests/ScreenshotTour/testIPadNarrow")
    else
      tests=("-only-testing:TeleplyUITests/ScreenshotTour")
    fi
    slug=$(echo "$device" | tr ' ' '-')
    TEST_RUNNER_SHOTS_DIR="$IOS_DIR/build/shots" xcodebuild test-without-building \
      -xctestrun "$XCTESTRUN" -destination "id=$udid" \
      "${tests[@]}" -collect-test-diagnostics never \
      -resultBundlePath "build/shots-$runtime-$slug.xcresult" 2>&1 | tee -a "build/shots/walk.log" | xcbeautify
    if [[ "${TELEPLY_CI_FILES:-}" == 1 && "${GITHUB_ACTIONS:-}" == true ]]; then
      fixture_data=$(xcrun simctl get_app_container "$udid" com.example.teleplysimulation.localfiles data)
      guest_inbox=$(xcrun simctl get_app_container "$udid" com.pocketagentdesk.teleply group.com.pocketagentdesk.teleply.media)
      python3 - "$fixture_data/Documents" "$guest_inbox/MediaInbox" <<'PY' | tee build/shots/file-verification.log
from pathlib import Path
import hashlib,sys
origin,shared=map(Path,sys.argv[1:])
sources=[origin/n for n in ('Memo.m4a','Notes.m4a','Summary.pdf')]
assert all(p.is_file() and p.stat().st_size > 0 for p in sources)
targets=sorted(shared.glob('*.ready'))
assert len(targets)==2 and not list(shared.glob('*.partial')), 'two completed batches required'
batches=[sorted(p.glob('[0-9][0-9]/*')) for p in targets]
single,multi=sorted(batches,key=len)
assert len(single)==1 and len(multi)==2
# UIKit may group the PDF and audio providers differently from the source app.
# Check the membership of each batch and the exact bytes of every named file.
assert [p.name for p in single]==[sources[0].name]
assert sorted(p.name for p in multi)==sorted(p.name for p in sources[1:])
received_by_name={p.name:p for p in single+multi}
assert len(received_by_name)==3
for source in sources:
    received=received_by_name[source.name]
    assert source.suffix==received.suffix, (source.name, received.name)
    assert hashlib.sha256(source.read_bytes()).digest()==hashlib.sha256(received.read_bytes()).digest()
    print('Verified',source.name,received.name,received.stat().st_size,'bytes')
print('Confirmed 2 atomic batches, 3 matching files, no uncommitted files')
PY
    fi
    xcrun simctl shutdown "$udid" || true
  done
done
ls -1 build/shots
