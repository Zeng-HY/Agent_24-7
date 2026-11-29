import argparse
from datetime import date
import json
from pathlib import Path
from relay_identity import Identity
from relay_voice import RelayVoice


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--state', type=Path, default=Path('/var/lib/agent-relay/accounts.sqlite3'))
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ('pro', 'free', 'show'):
        command = sub.add_parser(action)
        command.add_argument('email')
        if action == 'pro':
            command.add_argument('--until', type=date.fromisoformat, required=True)
    args = parser.parse_args()
    if not args.state.is_file():
        parser.error('找不到账号库')
    store = Identity(args.state)
    voice = RelayVoice(store)
    row = store.user(store.email(args.email))
    if row is None:
        parser.error('找不到账号')
    if args.action != 'show':
        until = args.until.isoformat() if args.action == 'pro' else None
        with store.connect() as db:
            db.execute('INSERT OR REPLACE INTO voice_plans VALUES (?,?,?,?)',
                       (row['id'], args.action, until, 'manual'))
    print(json.dumps(voice.state(row['id']), ensure_ascii=False))


if __name__ == '__main__':
    main()
