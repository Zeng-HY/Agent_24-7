import argparse
import base64
import os
from datetime import date
import json
from pathlib import Path
from relay_identity import Identity
from relay_voice import RelayVoice, read_voice_env


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--state', type=Path, default=Path('/var/lib/agent-relay/accounts.sqlite3'))
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ('pro', 'free', 'show'):
        command = sub.add_parser(action)
        command.add_argument('account', help='账号名或绑定的邮箱')
        if action == 'pro':
            command.add_argument('--until', type=date.fromisoformat, required=True)
    args = parser.parse_args()
    if os.name == 'posix' and os.geteuid() != 0:
        parser.error('请使用 sudo 运行 relay_admin.py')
    settings = read_voice_env() if args.action == 'show' else {}
    if os.name == 'posix':
        import pwd
        account = pwd.getpwnam('agent-relay')
        os.setgroups([])
        os.setgid(account.pw_gid)
        os.setuid(account.pw_uid)
    if not args.state.is_file():
        parser.error('找不到账号库')
    store = Identity(args.state)
    RelayVoice.ensure_tables(store)
    row = store.user(args.account)
    if row is None:
        parser.error('找不到账号')
    if args.action != 'show':
        until = args.until.isoformat() if args.action == 'pro' else None
        with store.connect() as db:
            db.execute('INSERT OR REPLACE INTO voice_plans VALUES (?,?,?,?)',
                       (row['id'], args.action, until, 'manual'))
        print('已更新账号方案')
        return
    key = settings.get('AR_VOICE_PASS_KEY')
    state = RelayVoice.account_state(store, row['id'], base64.b64decode(key, validate=True) if key else None,
                                    int(settings.get('AR_VOICE_CAP_S', 36000)))
    print(json.dumps(state, ensure_ascii=False))


if __name__ == '__main__':
    main()
