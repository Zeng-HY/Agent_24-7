"""The desktop app's relay link must not load the relay server (12-04).

The Windows build leaves the relay server's crypto library out. When relay_agent imported clean_target from
relay_service, and relay_service began to import relay_voice (and with it cryptography), the frozen dev.67 stopped at
startup with 「启动未完成，请检查运行环境。」. This runs in a fresh interpreter, so other tests' imports do not hide it.
"""
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class DesktopLinkImportTests(unittest.TestCase):
    def test_the_relay_link_loads_without_the_relay_server(self):
        code = ("import sys, relay_agent, relay_controller\n"
                "print(sorted(m for m in ('relay_service', 'relay_voice', 'cryptography') if m in sys.modules))")
        result = subprocess.run([sys.executable, "-c", code], cwd=ROOT, capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, 0, result.stderr[-2000:])
        self.assertEqual(result.stdout.strip(), "[]")

    def test_the_server_keeps_its_clean_target(self):
        import relay_service
        import relay_targets
        self.assertIs(relay_service.clean_target, relay_targets.clean_target)
        self.assertEqual(relay_targets.clean_target("/api/chats?t=secret&a=1"), "/api/chats?a=1")
        for bad in ("//evil", "http://x/", "/a\\b", "/a\r\nb", "relative"):
            with self.assertRaises(ValueError):
                relay_targets.clean_target(bad)


if __name__ == "__main__":
    unittest.main()
