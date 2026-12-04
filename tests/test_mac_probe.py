import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "apps/macos/probe"))
import mac_probe as probe


class MacProbeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = Path(folder.name)
        self.home = self.base / "home"
        self.apps = self.base / "Applications"
        self.apps.mkdir()
        self.tmp = self.base / "tmp"
        self.tmp.mkdir()

    def test_redacted_reports_from_fake_mac(self):
        agent = self.home / ".gemini/antigravity"
        (agent / "daemon").mkdir(parents=True)
        secret = "private-message-secret"
        hub = agent / "daemon/hub_1234.json"
        hub.write_text(json.dumps({"csrfToken": secret, "httpPort": 1234, secret: secret}))
        db = sqlite3.connect(agent / "state.db")
        db.execute("create table conversations(message text)")
        db.execute("insert into conversations values (?)", (secret,))
        db.commit()
        db.close()
        bundle = self.apps / "DeepSeek Harness.app"
        bundle.mkdir()
        ipc = self.tmp / "codex"
        ipc.mkdir()
        (ipc / (secret + ".sock")).touch()
        exe = str(bundle) + "/Contents/MacOS/DeepSeek Harness"

        def run(*args):
            if args[0].endswith("lsof"):
                return "n127.0.0.1:54321"
            if "args=" in args:
                return "dsh-desktop-host --token=" + secret
            return "101 " + exe

        agents = probe.collect(self.home, self.apps, self.tmp, run)
        report = {"system": {"macOS": "fixture"}, "agents": agents}
        dest = self.base / "output"
        probe.save(report, dest)
        data = agents["Antigravity"]["files"]["~/.gemini/antigravity"]
        self.assertEqual(data["hubs"]["daemon/hub_1234.json"], ["[field]", "csrfToken", "httpPort"])
        self.assertIn({"table": "conversations", "columns": ["message"]}, data["databases"][0]["schema"])
        self.assertEqual(agents["DeepSeek"]["processes"][0]["tcp_listen_ports"], [54321])
        self.assertEqual(agents["DeepSeek"]["processes"][0]["features"], ["dsh-desktop-host"])
        self.assertEqual(agents["Codex"]["tmp_ipc_candidates"], ["codex/[name].sock"])
        for path in dest.iterdir():
            self.assertNotIn(secret, path.read_text(encoding="utf-8"))
        self.assertEqual(json.loads((dest / "mac-probe-report.json").read_text(encoding="utf-8")), report)
        self.assertEqual(sorted(p.name for p in agent.iterdir()), ["daemon", "state.db"])
        with self.assertRaises(SystemExit):
            probe.save(report, dest)

    def test_missing_and_malformed(self):
        agent = self.home / ".gemini/antigravity"
        (agent / "daemon").mkdir(parents=True)
        (agent / "daemon/hub_9.json").write_text("{")
        (agent / "state.db").write_text("invalid")
        result = probe.collect(self.home, self.apps, self.tmp, lambda *args: None)
        data = result["Antigravity"]["files"]["~/.gemini/antigravity"]
        self.assertEqual(data["hubs"]["daemon/hub_9.json"], "unavailable")
        self.assertEqual(data["databases"][0]["schema"], "unavailable")
        self.assertFalse(result["Claude"]["files"]["~/.claude"]["directory_present"])


if __name__ == "__main__":
    unittest.main()
