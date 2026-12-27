#!/bin/bash
# Compiles the app and its walks for the simulator and keeps every word of the compiler: results/$WHAT/$WHAT.log.
set -eo pipefail
out="$RUNNER_TEMP/results/$WHAT"
mkdir -p "$out"
# Every file's errors at once, not only those of the first one.
defaults write com.apple.dt.Xcode IDEBuildingContinueBuildingAfterErrors -bool YES
source apps/ios/scripts/ci-common.sh
generate_project
cd "$IOS_DIR"
build() {
  xcodebuild build-for-testing -project Teleply.xcodeproj -scheme Teleply -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd \
    COMPILER_INDEX_STORE_ENABLE=NO ARCHS="$(uname -m)" 2>&1 | tee "$out/$1.log" | grep -E "error:|\*\* |^Testing" || true
  grep -q "TEST BUILD SUCCEEDED" "$out/$1.log"
}
if build "$WHAT"; then exit 0; fi
# A failure without a reason: the same pieces one by one, in a file that is no part of the app.
if ls "$GITHUB_WORKSPACE"/.github/pieces/*.swift >/dev/null 2>&1; then
  cp "$GITHUB_WORKSPACE"/.github/pieces/*.swift Teleply/Files/
  generate_project
  build probe || true
fi
exit 1
