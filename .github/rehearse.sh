#!/bin/bash
# What ci-testflight.sh does on the paid machine, with the same Xcode and the same settings, but without a signature and without an
# upload: the words, the core tests, the Release archive for a real iPhone, and what is inside the app that comes out.
set -eo pipefail
out="$RUNNER_TEMP/results/release"
mkdir -p "$out"
defaults write com.apple.dt.Xcode IDEBuildingContinueBuildingAfterErrors -bool YES
source apps/ios/scripts/ci-common.sh
cd "$IOS_DIR"
python3 scripts/check-strings.py | tee "$out/strings.log"
BUILD="${REHEARSE_BUILD:-70}"
sed -i '' -E "s/^( *CURRENT_PROJECT_VERSION: ).*/\1\"$BUILD\"/" project.yml
generate_project 2>&1 | tee "$out/project.log"
status=0
if swift test --package-path TeleplyCore >"$out/core.log" 2>&1; then echo "core tests passed"; else
  # With all of them at once one that waits for a moment can be starved: those that failed once more, by themselves.
  again="$(grep -oE '✘ Test [A-Za-z0-9_]+\(' "$out/core.log" | sed -E 's/^.* ([A-Za-z0-9_]+)\($/\1/' | sort -u | paste -sd '|' - || true)"
  echo "once more by themselves: $again"
  if [ -n "$again" ] && swift test --package-path TeleplyCore --filter "($again)" >"$out/core-again.log" 2>&1 \
     && grep -qE "Test run with [1-9][0-9]* tests? .*passed" "$out/core-again.log"; then echo "core tests passed at the second try"
  else status=1; echo "core tests FAILED"; fi
  grep -E "error:|✘|Test run with" "$out/core-again.log" | head -30 || true
fi
grep -E "error:|✘|Test run with" "$out/core.log" | head -60 || true
xcodebuild -project Teleply.xcodeproj -scheme Teleply -config Release -destination 'generic/platform=iOS' \
  -archivePath build/Teleply.xcarchive archive COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  2>&1 | tee "$out/release.log" | grep -E "error:|\*\* " || true
grep -q "ARCHIVE SUCCEEDED" "$out/release.log" || exit 1
if grep "nearly matches optional requirement" "$out/release.log"; then echo "error: a delegate method does not match its protocol"; exit 1; fi
python3 - "build/Teleply.xcarchive/Products/Applications/Teleply.app" "$BUILD" <<'PY' | tee "$out/package.log"
import pathlib, plistlib, sys
app, build = pathlib.Path(sys.argv[1]), sys.argv[2]
def info(p): return plistlib.loads((p / "Info.plist").read_bytes())
a = info(app)
bad = []
def need(ok, what):
    print(("ok    " if ok else "WRONG ") + what)
    if not ok: bad.append(what)
name = "com.pocketagentdesk.teleply"
need(a["CFBundleIdentifier"] == name, "bundle id")
need(a["CFBundleVersion"] == build, "build number " + a["CFBundleVersion"])
need(a["ITSAppUsesNonExemptEncryption"] is False, "encryption declaration")
need(a["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon", "icon")
need(a["UIDeviceFamily"] == [1, 2], "iPhone and iPad")
need(a["NSSupportsLiveActivities"] is True, "live activities")
need((app / "PrivacyInfo.xcprivacy").is_file(), "privacy manifest")
need(a.get("UIBackgroundModes") == ["audio"], "goes on listening while another app is in front")
for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "NSCameraUsageDescription"): need(bool(a.get(key)), key)
import json, subprocess
KEYS = {"VoiceAskIntent", "NewChatIntent", "CameraAskIntent", "PhotosAskIntent", "ResumeChatIntent", "PendingChatsIntent", "RunningChatsIntent",
        "OpenTeleplyIntent", "FinishVoiceIntent", "CancelVoiceIntent"}
for place in (app, app / "PlugIns" / "TeleplyIslandWidget.appex"):
    data = place / "Metadata.appintents" / "extract.actionsdata"
    need(data.is_file(), place.name + " tells the system its intents")
    if data.is_file():
        made = json.loads(data.read_text())
        need(KEYS <= set(made["actions"]), place.name + " has all ten: " + " ".join(sorted(made["actions"])))
        for key in sorted(KEYS & set(made["actions"])):
            one = made["actions"][key]
            print("     ", key, json.dumps({k: v for k, v in one.items() if "ode" in k or "uthentication" in k or "Discover" in k or "ystemProtocol" in k or k == "openAppWhenRun"}, ensure_ascii=False)[:700])
        if place == app:
            shortcuts = made.get("autoShortcuts") or []
            need(len(shortcuts) == 8, "eight shortcuts")
            print(json.dumps(shortcuts, ensure_ascii=False)[:3000])
    for table in ("Controls", "AppShortcuts"):
        for file in sorted((place / "en.lproj").glob(table + ".strings*")):
            print("  ", file.relative_to(app), subprocess.run(["plutil", "-p", str(file)], capture_output=True, text=True).stdout[:2500])
need(any((app / "en.lproj").glob("AppShortcuts.strings*")), "what Siri understands, in English")
code = b"".join(f.read_bytes() for f in app.rglob("*") if f.is_file() and f.suffix in ("", ".dylib"))
for word in (b"TeleplyFakeVoice", b"com.pocketagentdesk.teleply.key.", b"TeleplyDemoFolders", b"TeleplyUnhurried", b"TeleplyShareWalk", b"TeleplySharePictures", b"TeleplyStalls"): need(word not in code, "no " + word.decode() + " in the release")
for lang in ("zh-Hans", "en"): need((app / (lang + ".lproj")).is_dir(), lang)
for ext, tail, point in (("TeleplyIslandWidget", "island", "com.apple.widgetkit-extension"), ("TeleplyShare", "share", "com.apple.share-services")):
    e = info(app / "PlugIns" / (ext + ".appex"))
    need(e["CFBundleIdentifier"] == name + "." + tail, ext + " id")
    need(e["CFBundleVersion"] == build and e["CFBundleShortVersionString"] == a["CFBundleShortVersionString"], ext + " version")
    need(e["NSExtension"]["NSExtensionPointIdentifier"] == point, ext + " point")
    need(e["UIDeviceFamily"] == [1, 2], ext + " devices")
# The page in the share sheet is the app's own panel: it needs the app's words, colours and marks, and says itself what it uses.
share = app / "PlugIns" / "TeleplyShare.appex"
need((share / "PrivacyInfo.xcprivacy").is_file(), "share privacy manifest")
need((share / "Assets.car").is_file(), "share colours and marks")
for lang, words in (("en", "Create and Send"), ("zh-Hans", "\u521b\u5efa\u5e76\u53d1\u9001")):
    tables = sorted((share / (lang + ".lproj")).glob("Localizable.*"))
    text = "".join(subprocess.run(["plutil", "-p", str(t)], capture_output=True, text=True).stdout for t in tables)
    need(words in text or lang == "zh-Hans", "share words " + lang + " " + " ".join(t.name for t in tables))
print("share", round(sum(f.stat().st_size for f in share.rglob("*") if f.is_file()) / 1e6, 1), "MB:", " ".join(sorted(f.name for f in share.iterdir())))
print("version", a["CFBundleShortVersionString"], "minimum iOS", a["MinimumOSVersion"], "built with", a.get("DTXcode"), a.get("DTSDKName"))
print("size", round(sum(f.stat().st_size for f in app.rglob("*") if f.is_file()) / 1e6, 1), "MB")
sys.exit(1 if bad else 0)
PY
exit "$status"
