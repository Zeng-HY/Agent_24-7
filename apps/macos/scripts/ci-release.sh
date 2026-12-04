#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/ci-common.sh"
: "${MAC_CERTIFICATE_BASE64:?}" "${MAC_CERTIFICATE_PASSWORD:?}" "${MAC_SIGN_IDENTITY:?}"
: "${APPLE_ID:?}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_PASSWORD:?}"
build_app Release
private="$(mktemp -d)"
trap 'rm -f "$private/cert.p12"; rmdir "$private" || true' EXIT
printf '%s' "$MAC_CERTIFICATE_BASE64" | base64 -D > "$private/cert.p12"
keychain initialize
keychain add-certificates --certificate "$private/cert.p12" --certificate-password "$MAC_CERTIFICATE_PASSWORD"
# Harden every nested Mach-O before signing the outer app. --deep alone skips binaries in Resources.
while IFS= read -r -d '' item; do
  if file -b "$item" | grep -q Mach-O; then
    codesign --force --timestamp --options runtime --sign "$MAC_SIGN_IDENTITY" "$item"
  fi
done < <(find "$app/Contents" -type f -print0)
codesign --force --deep --timestamp --options runtime --sign "$MAC_SIGN_IDENTITY" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
notarize() {
  xcrun notarytool submit "$1" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_PASSWORD" --wait --output-format json > "$2"
  [[ "$(plutil -extract status raw "$2")" == Accepted ]]
}
ditto -c -k --keepParent "$app" build/notarize.zip
notarize build/notarize.zip build/logs/notary-app.json
xcrun stapler staple "$app"
mkdir -p build/disk
ditto "$app" build/disk/TeleplyMac.app
hdiutil create -ov -format UDZO -volname Teleply -srcfolder build/disk build/TeleplyMac.dmg
codesign --timestamp --sign "$MAC_SIGN_IDENTITY" build/TeleplyMac.dmg
notarize build/TeleplyMac.dmg build/logs/notary-dmg.json
xcrun stapler staple build/TeleplyMac.dmg
xcrun stapler validate build/TeleplyMac.dmg
