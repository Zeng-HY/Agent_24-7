"""The server package: dist/agent-relay-0.27.0-dev.zip, everything at its top level, as README-027.md unpacks it.

    python deploy/relay/pack-027.py
"""
from pathlib import Path
import argparse
from datetime import datetime, timezone
import json
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
RELAY = ['relay_service.py', 'relay_identity.py', 'relay_accounts.py', 'relay_mail.py', 'relay_transport.py', 'relay_targets.py', 'relay_pages.py',
         'relay_push.py', 'windows-version.json', 'relay_routing.js', 'relay_account.html', 'relay_account.css', 'relay_account.js',
         'requirements-relay.txt', 'relay_voice.py', 'relay_admin.py']
DEPLOY = ['stage-027.sh', 'update-027.sh', 'install-027.sh', 'switch-027.py', 'switch-domain.py', 'configure-mail.py', 'configure-push.py',
          'check-island-topic.py', 'agent-relay-027.service', 'README-027.md', 'voice-admin.py']
# pocketagentdesk.com's pages (switch-domain.py puts them in /var/www/pocketagentdesk), with the account page's icons
SITE = ['index.html', 'privacy.html', 'support.html', 'site.css']
ICONS = ['favicon.svg', 'favicon-dark.svg', 'apple-touch-icon.png']


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT, text=True).strip()


def main(argv=None):
    parser = argparse.ArgumentParser()
    for flag in ('--allow-branch', '--allow-dirty', '--skip-tests'):
        parser.add_argument(flag, action='store_true')
    args = parser.parse_args(argv)
    branch = git('rev-parse', '--abbrev-ref', 'HEAD')
    if branch != 'main' and not args.allow_branch:
        raise SystemExit('打包需要 main 分支')
    if not args.allow_dirty and git('status', '--porcelain', '--untracked-files=no'):
        raise SystemExit('请先提交工作区改动')
    build = dict(branch=branch, commit=git('rev-parse', 'HEAD'),
                 built_at=datetime.now(timezone.utc).isoformat())
    if not args.skip_tests:
        tests = [p for p in sorted((ROOT/'tests').glob('test_relay_*.py')) if p.name != 'test_relay_mobile_layout.py'] + [ROOT/'tests/test_voice_service.py']
        subprocess.run([sys.executable, '-m', 'pytest', *tests], cwd=ROOT, check=True)
    # the ICP number, the operator and the contact address go on public pages: never ship a blank one
    for path in [ROOT / 'relay_account.html', *(ROOT / 'deploy' / 'site' / name for name in SITE)]:
        if '待填' in path.read_text(encoding='utf-8'):
            raise SystemExit(f'{path.relative_to(ROOT)} 里还有“待填”，先填好再打包')
    out = ROOT / 'dist' / 'agent-relay-0.27.0-dev.zip'
    out.parent.mkdir(exist_ok=True)
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        z.writestr('build-info.json', json.dumps(build))
        for name in SITE:
            z.write(ROOT / 'deploy' / 'site' / name, 'site/' + name)
        for name in ICONS:
            z.write(ROOT / 'static' / name, 'site/' + name)
        for name in RELAY:
            z.write(ROOT / name, name)
        for name in ['theme.js','theme.css','favicon.svg','favicon-dark.svg','favicon.ico','icon-maskable-512.png','apple-touch-icon.png']:
            z.write(ROOT/'static'/name, 'static/'+name)
        for name in DEPLOY:
            info = zipfile.ZipInfo.from_file(ROOT / 'deploy' / 'relay' / name, name)
            if name.endswith('.sh'):
                info.external_attr = 0o755 << 16
            data=(ROOT / 'deploy' / 'relay' / name).read_bytes()
            if name.endswith('.sh'):data=data.replace(b'\r\n',b'\n')
            z.writestr(info, data, zipfile.ZIP_DEFLATED)
    print(out)


if __name__ == '__main__':
    main()
