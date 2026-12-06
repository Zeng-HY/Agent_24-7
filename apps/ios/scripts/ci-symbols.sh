#!/bin/bash
# ios-native-symbols: archives the commit of a past TestFlight build again (same Xcode, same build number) to get
# the dSYM Codemagic did not keep, prints its UUID next to the executable's and resolves crash addresses with atos.
# Nothing is uploaded. Variables: SYMBOL_BUILD (the TestFlight build number, e.g. 56) and SYMBOL_ADDRESSES
# (hexadecimal addresses separated by spaces: 0x100000000 + offsetIntoBinaryTextSegment from MetricKit).
set -euo pipefail
source "$(dirname "$0")/ci-common.sh"

: "${SYMBOL_BUILD:?set SYMBOL_BUILD}"
: "${SYMBOL_ADDRESSES:?set SYMBOL_ADDRESSES}"
cd "$IOS_DIR"
sed -i '' -E "s/^( *CURRENT_PROJECT_VERSION: ).*/\1\"$SYMBOL_BUILD\"/" project.yml
generate_project
xcode-project use-profiles --project Teleply.xcodeproj
xcode-project build-ipa --project Teleply.xcodeproj --scheme Teleply --config Release
archive=$(ls -d build/ios/xcarchive/*.xcarchive | head -n 1)
dsym="$archive/dSYMs/Teleply.app.dSYM"
echo "== dSYM UUID"
dwarfdump --uuid "$dsym"
echo "== executable UUID"
dwarfdump --uuid "$archive/Products/Applications/Teleply.app/Teleply" || true
echo "== atos"
# shellcheck disable=SC2086
atos -arch arm64 -o "$dsym/Contents/Resources/DWARF/Teleply" -l 0x100000000 $SYMBOL_ADDRESSES
mkdir -p build
(cd "$archive/dSYMs" && zip -qry "$IOS_DIR/build/dsyms.zip" .)
echo "dSYMs zipped to build/dsyms.zip"
