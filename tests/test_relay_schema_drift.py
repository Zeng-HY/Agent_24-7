"""The live relay database has columns this code does not know (the 11-21 build added push_phones.topic,
devices.kind and device_authorizations.kind). Registering a phone and binding a computer must still work there, as they
do on a fresh database. On 11-24 the positional INSERTs failed with "table push_phones has 12 columns but 11 values
were supplied" (HTTP 500 on 遥应通知)."""
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import relay_push
from relay_identity import Identity

LIVE_EXTRA = ("ALTER TABLE push_phones ADD COLUMN topic TEXT DEFAULT ''",
              "ALTER TABLE devices ADD COLUMN kind TEXT DEFAULT 'computer'",
              "ALTER TABLE device_authorizations ADD COLUMN kind TEXT DEFAULT 'computer'")


class SchemaDriftTests(unittest.TestCase):
    def run_steps(self, extended):
        with tempfile.TemporaryDirectory() as temp:
            store = Identity(Path(temp) / 'state.db')
            if extended:
                with store.connect() as db:
                    for statement in LIVE_EXTRA:
                        db.execute(statement)
            store.register('owner', 'owner-password-1', store.grant('invite'))
            session = store.login('owner', 'owner-password-1')
            owner = store.owner(session)
            # a computer through the window's authorization (relay_identity) and through the old bind code (relay_accounts)
            device = store.approve(session, store.start_authorization('k' * 43, '我的电脑'))
            old = store.bind(store.grant('bind', owner), '旧电脑', 'owner')
            # an Android phone and a new iPhone registering for 遥应通知
            push = relay_push.Push(store, object(), sender=None, clock=lambda: 1_800_000_000.0)
            push.register(owner, {'token': 'a' * 64, 'platform': 'android', 'environment': 'relay', 'label': 'Pixel',
                                  'version': '1.0.10', 'language': 'zh-Hans'})
            push.register(owner, {'token': 'b' * 64, 'platform': 'ios', 'environment': 'production', 'label': 'iPhone',
                                  'version': '0.7.6', 'language': 'zh-Hans'})
            with store.connect() as db:
                devices = {r['id']: dict(r) for r in db.execute('SELECT * FROM devices')}
                phones = {r['token']: dict(r) for r in db.execute('SELECT * FROM push_phones')}
            self.assertEqual(devices[device]['label'], '我的电脑')
            self.assertEqual(devices[old['id']]['label'], '旧电脑')
            self.assertEqual((phones['a' * 64]['platform'], phones['a' * 64]['environment']), ('android', 'relay'))
            self.assertEqual((phones['b' * 64]['platform'], phones['b' * 64]['environment']), ('ios', 'production'))
            if extended:  # the columns this code does not write keep their defaults
                self.assertEqual({d['kind'] for d in devices.values()}, {'computer'})
                self.assertEqual({p['topic'] for p in phones.values()}, {''})

    def test_fresh_database(self):
        self.run_steps(extended=False)

    def test_live_database_with_the_11_21_columns(self):
        self.run_steps(extended=True)


if __name__ == '__main__':
    unittest.main()
