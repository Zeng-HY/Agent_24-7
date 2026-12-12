from pathlib import Path
from unittest.mock import Mock

import pytest

import codex_apptools
import deepseek_control
import test_codex_apptools as fixtures


@pytest.fixture
def codex():
    case = fixtures.AppToolsBridgeTests()
    case.setUp()
    try:
        yield case
    finally:
        case.doCleanups()


@pytest.mark.parametrize("status,mode,turn,accepted", [
    ("idle", "send", None, True),
    ("idle", "queue", "turn-1", False),
    ("idle", "steer", "turn-1", False),
    ("active", "send", None, False),
    ("active", "queue", "old", False),
    ("active", "steer", "turn-1", True),
    ("active", "queue", "turn-1", True),
    ("systemError", "send", None, False),
])
def test_codex_delivery(codex, status, mode, turn, accepted):
    codex.pipe_status["type"] = status
    body = dict(id=fixtures.TID, text="mock", request_id="console-test-0001",
                desktop_intent=mode, intent="auto" if mode == "send" else mode, expected_turn=turn)
    if accepted:
        result = codex.bridge.send(body)
        assert result["accepted"]
        assert result["delivery_state"] == ("queued" if mode == "queue" else "accepted")
    else:
        with pytest.raises(codex_apptools.AppToolsError) as error:
            codex.bridge.send(body)
        assert error.value.not_submitted
    assert len(codex.sent_calls) == int(accepted and mode != "queue")


@pytest.mark.parametrize("status,mode,turn,accepted", [
    ("idle", "send", None, True), ("running", "send", None, False),
    ("running", "steer", "1", True), ("running", "queue", "1", True),
    ("running", "steer", "2", False), ("idle", "queue", "1", False),
    ("waiting", "steer", "1", False),
])
def test_deepseek_delivery(status, mode, turn, accepted):
    bridge = Mock()
    bridge.state.return_value = dict(status=status, turn_id="1")
    body = dict(desktop_intent=mode, intent="steer" if mode == "send" else mode, expected_turn=turn)
    check = deepseek_control.Bridge._check_desktop_intent
    if accepted:
        check(bridge, "mock", body)
    else:
        with pytest.raises(deepseek_control.DeepSeekError) as error:
            check(bridge, "mock", body)
        assert error.value.not_submitted
def test_browser_keyboard_and_intent():
    from playwright.sync_api import sync_playwright

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(channel="msedge", headless=True)
        page = browser.new_page()
        page.set_content("""<html data-console="1"><textarea id="cvText">draft</textarea>
          <textarea id="newText"></textarea><div id="referenceSuggestions" hidden></div></html>""")
        page.evaluate("""() => {
          window.$ = id => document.getElementById(id);
          window.cur = {app:'codex',id:'x'};
          window.state = {available:true,running:true,active_turn_id:'a'};
          window.controlStateFor = () => state;
          window.Agents = {modesNow:() => ['send','queue','steer']};
          window.updateSendButton = () => {};
          window.pendingSends = new Map();
          window.chatKey = me => me.id;
          window.sending = false;
          window.api = async () => ({...state});
          window.actions = [];
          window.toast = reason => actions.push(reason);
          window.sendConv = mode => actions.push(mode);
          window.sendNew = () => actions.push('create');
        }""")
        page.add_script_tag(path=str(Path(__file__).resolve().parents[1] / "static/console-input.js"))
        box = page.locator("#cvText")
        box.press("Enter")
        box.press("Control+Enter")
        box.press("Shift+Enter")
        assert "\n" in box.input_value()
        box.dispatch_event("keydown", {"key":"Enter","isComposing":True})
        box.dispatch_event("keydown", {"key":"Enter","repeat":True})
        page.locator("#referenceSuggestions").evaluate("e => e.hidden = false")
        box.press("Control+Enter")
        page.locator("#referenceSuggestions").evaluate("e => e.hidden = true")
        page.evaluate("() => {window.api=async () => ({...state,active_turn_id:'b'})}")
        box.press("Enter")
        page.locator("#newText").press("Control+Enter")
        page.locator("#newText").press("Enter")
        assert page.evaluate("actions") == [
            "steer", "queue", "当前轮次已变化，请重新确认", "当前没有可排队任务", "create",
        ]
        browser.close()
