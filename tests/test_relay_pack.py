"""Every relay module the packed files import is in the package, and the server scripts install every packed file.
On 12-04 fba1ed6 moved clean_target into relay_targets.py, but pack-027.py, update-027.sh and stage-027.sh did not
list it, so a package built from main would not have started on the server (update-027.sh would have rolled back).
pack-027.py runs this file (tests/test_relay_*.py), so a missing module now stops the packing instead."""
import importlib.util
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RELAY_DIR = ROOT / 'deploy' / 'relay'


def load_pack():
    spec = importlib.util.spec_from_file_location('pack_027', RELAY_DIR / 'pack-027.py')
    pack = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pack)
    return pack


def imported_relay_modules(path):
    return set(re.findall(r'(?m)^\s*(?:from|import)\s+(relay_\w+)', path.read_text(encoding='utf-8')))


def shell_list(script, pattern):
    match = re.search(pattern, (RELAY_DIR / script).read_text(encoding='utf-8'))
    assert match, f'{script}: file list not found'
    return set(match.group(1).split())


def test_packed_relay_files_import_only_packed_modules():
    packed = set(load_pack().RELAY)
    missing = {}
    for name in sorted(n for n in packed if n.endswith('.py')):
        for module in sorted(imported_relay_modules(ROOT / name)):
            if module + '.py' not in packed:
                missing.setdefault(name, []).append(module + '.py')
    assert not missing, f'pack-027.py RELAY lacks modules that packed files import: {missing}'


def test_server_scripts_install_every_packed_relay_file():
    packed = set(load_pack().RELAY)
    update = shell_list('update-027.sh', r'(?m)^files=\(([^)]*)\)')
    stage = shell_list('stage-027.sh', r'(?m)^for file in ([^;]*); do')
    assert not packed - update, f'update-027.sh does not install {sorted(packed - update)}'
    assert not packed - stage, f'stage-027.sh does not install {sorted(packed - stage)}'
