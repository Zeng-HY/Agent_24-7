import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import action_golden_fixtures


class ActionGoldenTests(unittest.TestCase):
    def test_explicit_not_submitted_is_already_definitive(self):
        from types import SimpleNamespace
        from unittest.mock import Mock, patch
        from agents.codex import CodexAgent
        from codex_apptools import AppToolsError
        agent, backend = CodexAgent(), Mock()
        handler = SimpleNamespace(server=SimpleNamespace(codex=backend), _json=Mock())
        send = Mock(side_effect=AppToolsError("桌面未接管", 409, code="not_taken", not_submitted=True))
        with patch.object(agent, "_backend", return_value=("apptools", backend)):
            agent._run_codex_post(handler, {"id":"bad", "request_id":"req-err"}, send, sending=True)
        backend.receipt.assert_not_called()
        result, status = handler._json.call_args.args
        self.assertEqual((status, result["not_submitted"], result["state"]), (409, True, "rejected"))

    def test_action_outputs_match_the_recorded_bundle(self):
        expected = json.loads((HERE / "fixtures" / "action-golden.json").read_text(encoding="utf-8"))
        self.assertEqual(action_golden_fixtures.build(), expected)


if __name__ == "__main__":
    unittest.main()
