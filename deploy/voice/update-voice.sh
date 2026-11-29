#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
target=/opt/teleply-voice
test -x "$target/venv/bin/python"
"$target/venv/bin/python" -m pip install -r requirements-voice.txt
install -m 644 voice_service.py voice.py voice_terms.py app_paths.py voice_tidy_prompt.txt requirements-voice.txt "$target/"
install -m 755 issuer.sh "$target/"
install -m 644 teleply-voice.service /etc/systemd/system/
systemctl daemon-reload
systemctl restart teleply-voice
