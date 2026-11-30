"""Build the standalone package from committed files (including shell LF endings)."""
import ast
import hashlib
from pathlib import Path
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def source(name):
    return subprocess.check_output(['git','show','HEAD:'+name],cwd=ROOT)


def literal(name, field):
    for node in ast.parse(source(name)).body:
        if isinstance(node, ast.Assign) and any(isinstance(t,ast.Name) and t.id == field for t in node.targets):
            return ast.literal_eval(node.value)
    raise ValueError(field)


def main():
    if subprocess.check_output(['git','status','--porcelain'],cwd=ROOT):
        raise SystemExit('请先提交工作树改动')
    version = literal('voice_service.py','VERSION')
    archive = ROOT/'dist'/f'teleply-voice-{version}.zip'
    archive.parent.mkdir(exist_ok=True)
    files = ['voice_service.py','voice.py','voice_terms.py','voice_sound.py','app_paths.py',
             'voice_tidy_prompt.txt']
    files.extend(subprocess.check_output(['git','ls-files','deploy/voice'],cwd=ROOT,text=True).splitlines())
    members = {Path(filename).name:source(filename) for filename in files}
    members['voice_terms.txt'] = literal('voice_terms.py','DEFAULT_TEXT').encode()
    with zipfile.ZipFile(archive,'w') as out:
        for name, data in sorted(members.items()):
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = (0o755 if name.endswith('.sh') else 0o644) << 16
            out.writestr(info,data,zipfile.ZIP_DEFLATED)
    print(archive,hashlib.sha256(archive.read_bytes()).hexdigest())


if __name__ == '__main__':
    main()
