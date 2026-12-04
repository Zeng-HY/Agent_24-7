#!/bin/sh
set -eu
umask 077
exec "${PYTHON3:-python3}" -B "$(dirname "$0")/mac_probe.py" "$@"
