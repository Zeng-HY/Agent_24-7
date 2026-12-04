#!/bin/bash
set -euo pipefail
mac="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$mac"
mkdir -p build/logs

build_app() {
  local config="$1"
  python3 scripts/check-strings.py
  bash scripts/bundle-python.sh
  generated/python/bin/python3 scripts/icons.py
  # Reuse the iOS workflow's checksum-pinned generator with this project's paths.
  source ../ios/scripts/ci-common.sh
  IOS_DIR="$mac"
  generate_project
  swift test --package-path MacCore 2>&1 | tee build/logs/unit.log
  xcodebuild -scheme TeleplyMac -project TeleplyMac.xcodeproj -configuration "$config" \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData \
    ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build 2>&1 | tee build/logs/xcodebuild.log
  app="$mac/build/DerivedData/Build/Products/$config/TeleplyMac.app"
  "$app/Contents/Resources/python/bin/python3" -I -c 'import aiohttp, ssl, sqlite3'
}
