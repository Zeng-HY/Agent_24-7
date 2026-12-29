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
# Compiled for its own sake: which lines take the compiler longer than three seconds, and an end to those that take a minute.
slow=()
case "$WHAT" in compile-*)
  slow=('OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -warn-long-function-bodies=3000 -Xfrontend -warn-long-expression-type-checking=3000 -Xfrontend -solver-expression-time-threshold=60') ;;
esac
build() {
  date -u
  xcodebuild build-for-testing -project Teleply.xcodeproj -scheme Teleply -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd "${slow[@]+"${slow[@]}"}" \
    COMPILER_INDEX_STORE_ENABLE=NO ARCHS="$(uname -m)" 2>&1 | tee "$out/$1.log" | grep -E "error:|\*\* |^Testing" || true
  grep -q "TEST BUILD SUCCEEDED" "$out/$1.log"
}
if build "$WHAT"; then
  # For the walks on other machines of this kind (KEEP=1). What only a compiler needs stays behind.
  if [ "${KEEP:-0}" = 1 ]; then tar -cf "$RUNNER_TEMP/products.tar" --exclude '*.swiftmodule' --exclude '*.o' -C build/dd/Build Products; ls -lh "$RUNNER_TEMP/products.tar"; fi
  exit 0
fi
# A failure without a reason: the same pieces one by one, in a file that is no part of the app.
if ls "$GITHUB_WORKSPACE"/.github/pieces/*.swift >/dev/null 2>&1; then
  cp "$GITHUB_WORKSPACE"/.github/pieces/*.swift Teleply/Files/
  generate_project
  build probe || true
fi
exit 1
