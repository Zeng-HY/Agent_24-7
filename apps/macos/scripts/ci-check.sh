#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/ci-common.sh"
build_app Debug
binary="$app/Contents/MacOS/TeleplyMac"
ready="$mac/build/window-id"
rm -f "$ready" "$ready.healthy" build/status.png build/shots.zip
runtime_data="$(mktemp -d "$mac/build/smoke.XXXXXX")"
AR_DATA_DIR="$runtime_data" TELEPLY_SHOT_READY="$ready" "$binary" --show >build/logs/app.log 2>&1 &
pid=$!
finish() {
  kill -USR1 "$pid" 2>/dev/null || true
  wait "$pid" || true
  local backendlog="$runtime_data/backend.log"
  if [[ -f "$backendlog" ]]; then cp "$backendlog" build/logs/; fi
  (cd build && zip -qr shots.zip logs)
}
trap finish EXIT
for ((n=0;n<45;n++)); do [[ -s "$ready" ]] && break; kill -0 "$pid"; sleep 1; done
test -s "$ready"
for ((n=0;n<30;n++)); do [[ -s "$ready.healthy" ]] && break; kill -0 "$pid"; sleep 1; done
screencapture -x -o -l "$(cat "$ready")" build/status.png
test -s build/status.png
(cd build && zip -q shots.zip status.png)
test -s "$ready.healthy" || { echo "Local backend health check failed; inspect logs/backend.log in shots.zip" >&2; exit 1; }
