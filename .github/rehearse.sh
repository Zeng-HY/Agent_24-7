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
BUILD="${REHEARSE_BUILD:-69}"
sed -i '' -E "s/^( *CURRENT_PROJECT_VERSION: ).*/\1\"$BUILD\"/" project.yml
generate_project 2>&1 | tee "$out/project.log"
status=0
if swift test --package-path TeleplyCore >"$out/core.log" 2>&1; then echo "core tests passed"; else status=1; echo "core tests FAILED"; fi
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
for lang in ("zh-Hans", "en"): need((app / (lang + ".lproj")).is_dir(), lang)
for ext, tail, point in (("TeleplyIslandWidget", "island", "com.apple.widgetkit-extension"), ("TeleplyShare", "share", "com.apple.share-services")):
    e = info(app / "PlugIns" / (ext + ".appex"))
    need(e["CFBundleIdentifier"] == name + "." + tail, ext + " id")
    need(e["CFBundleVersion"] == build and e["CFBundleShortVersionString"] == a["CFBundleShortVersionString"], ext + " version")
    need(e["NSExtension"]["NSExtensionPointIdentifier"] == point, ext + " point")
    need(e["UIDeviceFamily"] == [1, 2], ext + " devices")
print("version", a["CFBundleShortVersionString"], "minimum iOS", a["MinimumOSVersion"], "built with", a.get("DTXcode"), a.get("DTSDKName"))
print("size", round(sum(f.stat().st_size for f in app.rglob("*") if f.is_file()) / 1e6, 1), "MB")
sys.exit(1 if bad else 0)
PY
exit "$status"
