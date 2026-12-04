#!/bin/bash
set -euo pipefail
mac="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$mac/../.." && pwd)"
cd "$mac"
mkdir -p generated/backend build
# uv-managed CPython is a relocatable python-build-standalone install. Do not copy a Homebrew venv.
command -v uv >/dev/null || brew install uv
export UV_PYTHON_INSTALL_DIR="$mac/build/managed"
uv python install 3.12.12
interpreter=$(uv python find --managed-python 3.12.12)
prefix=$("$interpreter" -I -c 'import sys; print(sys.base_prefix)')
rsync -a --delete "$prefix/" generated/python/
python="$mac/generated/python/bin/python3"
"$python" -I -c 'from pathlib import Path; import ssl, sqlite3, sys; assert Path(sys.prefix).resolve() == Path("generated/python").resolve()'
if [[ -f "$root/requirements-macos.txt" ]]; then
  requirements="$root/requirements-macos.txt"
else
  requirements="$mac/build/requirements-macos.txt"
  awk '!/^(comtypes|pywin32|uiautomation|pywebview|pystray)==/' "$root/requirements.txt" > "$requirements"
fi
uv pip install --break-system-packages --python "$python" -r "$requirements"
# Copy tracked program assets only. Preserve package paths and exclude developer credentials and user data.
packages=(agents)
for init in "$root"/*/__init__.py; do
  [[ -f "$init" ]] || continue
  package="$(basename "$(dirname "$init")")"
  [[ "$package" == tests ]] || packages+=("$package")
done
git -C "$root" ls-files -z -- ':(top,glob)*.py' ':(top,glob)*.html' ':(top,glob)*.css' ':(top,glob)*.js' "${packages[@]}" static 'windows-version.json' 'macos-version.json' 'voice_tidy_prompt.txt' |
  rsync -a --from0 --files-from=- "$root/" generated/backend/
cp scripts/mac_rebind.py generated/backend/
if grep -q -- "--backend-only" generated/backend/relay_desktop.py; then
  echo --backend-only > generated/backend/mode
else
  echo --serve > generated/backend/mode
fi
