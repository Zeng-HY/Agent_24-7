#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
target=/opt/teleply-voice
test -x "$target/venv/bin/python"
"$target/venv/bin/python" -m pip install -r requirements-voice.txt
install -m 644 voice_service.py voice.py voice_terms.py voice_sound.py app_paths.py voice_tidy_prompt.txt requirements-voice.txt "$target/"
install -m 755 issuer.sh "$target/"
install -m 644 teleply-voice.service /etc/systemd/system/
systemctl daemon-reload
if ! systemctl restart teleply-voice || ! timeout 10 bash -c '
    until curl -fsS http://127.0.0.1:8790/healthz 2>/dev/null; do sleep 0.25; done'; then
    echo 'journalctl -u teleply-voice -n 20 --no-pager' >&2
    journalctl -u teleply-voice -n 20 --no-pager
    exit 1
fi
echo
