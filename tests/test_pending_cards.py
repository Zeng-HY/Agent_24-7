"""Shared pending-card contract, exercised with native-shaped synthetic prompts."""
import copy
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import pytest

import pending_cards as pc
import test_generic_cards as generic_tests


def pair(app, state):
    card, = pc.cards_for(app, "session", state)
    return pc.find(app, "session", state, card["id"])


def answer(app, state, **body):
    card, native = pair(app, state)
    return pc.native_answer(app, "session", card, native, pc.normalize_answers(card, body), "req")


def check(card, kind, title, body, detail, where, options):
    assert (card["kind"], card["title"], card["body"], card["detail"]) == (kind, title, body, detail)
    assert card["answerable"] and card["free_text_where"] == where
    q, = card["questions"]
    assert [o["label"] for o in q["options"]] == options
    assert [o["key"] for o in q["options"]] == [str(i + 1) for i in range(len(options))]
    assert not any(o["danger"] for o in q["options"])
    return q


@pytest.mark.parametrize("app", ["codex", "antigravity"])
def test_generic_approval(app):
    labels = ["允许一次", "拒绝"]
    row = dict(id="approval:turn:r", kind="approval", approval_type="command", command="npm test")
    if app == "antigravity":
        labels.insert(1, "本对话里这条都允许")
        row = dict(id="traj:1", kind="approval", title="运行命令", detail="npm test", status="pending")
    row["questions"] = [dict(id="decision", question="允许吗？", options=[dict(label=v) for v in labels])]
    state = dict(questions=[row])
    q = check(pair(app, state)[0], "approval", "运行命令", "允许吗？", "npm test", "none", labels)
    assert q["id"] == "decision" and not q["allow_free_text"]
    assert [o["label"] for o in q["options"] if o["remembers"]] == labels[1:-1]
    assert answer(app, state, option_key="1") == dict(id="session", request_id="req",
                                                     question_id=row["id"], answers={"decision": ["允许一次"]})


@pytest.mark.parametrize("app", ["codex", "antigravity"])
def test_generic_question(app):
    header = "方案" if app == "codex" else ""
    row = dict(id="question:t:2:r", kind="native" if header else "question", answer_revision="rev",
               title=app, questions=[dict(id="q", header=header, question="选哪些？", isMultiple=True,
                                          isOther=True, isSecret=False, options=[dict(label="甲", description="说明")])])
    state = dict(questions=[row])
    q = check(pair(app, state)[0], "question", header or "有问题要问你", "选哪些？", "", "here", ["甲"])
    assert q == dict(id="q", header=header, text="选哪些？", multi=True, allow_free_text=True, secret=False,
                     options=[dict(key="1", label="甲", description="说明", danger=False, selected=False, remembers=False)])
    assert answer(app, state, answers={"q": dict(keys=["1"], text="补充")}) == dict(
        id="session", request_id="req", question_id=row["id"], answer_revision="rev", answers={"q": ["甲", "补充"]})


def test_codex_placeholder_and_history():
    state = dict(questions=[dict(id="p", request_id="desktop-approval", kind="approval"),
                            dict(id="old", answers={"a": ["x"]}), None, dict(id="done", status="done")])
    card, _ = pair("codex", state)
    assert card["questions"] == [] and not card["answerable"]
    assert pc.cards_for("codex", "s", None) == []


def test_deepseek_approval():
    state = dict(interactions=[dict(event="approval/request", eventId="e",
                                    request=dict(toolName="edit", reason={"file": "a.txt"}, displayReason="修改文件"))])
    q = check(pair("deepseek", state)[0], "approval", "请求批准：edit", "", "修改文件", "none", ["允许一次", "拒绝"])
    assert q["id"] == "decision" and q["text"] == "允许这一步吗？"
    for key, choice in [("1", "allowed-once"), ("2", "rejected")]:
        assert answer("deepseek", state, option_key=key) == dict(id="session", event_id="e", choice=choice)


def test_deepseek_question():
    state = dict(interactions=[dict(event="user-questions/request", eventId="e", request=dict(wait=dict(callId="c")))],
                 questions=[dict(callId="c", questions=[dict(id="q", question="选哪个？", detail="说明", multiSelect=True,
                                                              options=[dict(label="甲"), dict(label="乙")])])])
    q = check(pair("deepseek", state)[0], "question", "有问题要问你", "选哪个？", "说明", "here", ["甲", "乙"])
    assert q["id"] == "q" and q["multi"] and q["allow_free_text"]
    assert answer("deepseek", state, option_keys=["2", "1"]) == dict(
        id="session", call_id="c", event_id="e", answers=[dict(id="q", selected=["乙", "甲"], custom="")])
    assert answer("deepseek", state, text="另选")["answers"] == [dict(id="q", selected=[], custom="另选")]


def test_claude_prompt():
    state = dict(prompt=dict(title="请求修改\na.txt", choices=[dict(name="Always allow", label="始终允许", token="t")]))
    q = check(pair("claude", state)[0], "approval", "请求修改", "", "a.txt", "none", ["始终允许"])
    assert q["options"][0]["remembers"]
    assert answer("claude", state, option_key="1") == dict(id="session", token="t")
    original = pair("claude", state)[0]["id"]
    state["prompt"]["choices"][0]["token"] = None
    assert pair("claude", state)[0]["id"] == original
    with pytest.raises(pc.AnswerError) as exc:
        answer("claude", state, option_key="1")
    assert exc.value.reason_code == "not_ready"


def test_claude_hook_question_and_plan():
    state = dict(prompt=dict(title="选哪些？", progress="1 / 2", other={"name": "Other"},
                             choices=[dict(name="甲", label="✓ 甲", pressed=True, token="pick")],
                             nav=[dict(name="Next", label="下一步", token="next")]))
    card, _ = pair("claude", state)
    q = check(card, "question", "有问题要问你", "选哪些？", "", "vendor_app", ["甲"])
    assert q["options"][0]["selected"] and not q["multi"] and not q["allow_free_text"]
    assert card["nav"] == [dict(key="nav:Next", label="下一步")] and card["progress"] == "1 / 2"
    assert answer("claude", state, option_key="nav:Next") == dict(id="session", token="next")
    state["settings"] = {"mode": "plan"}
    check(pair("claude", state)[0], "plan_choice", "计划与执行选项", "选哪些？", "", "vendor_app", ["甲"])
    assert answer("claude", state, option_key="1")["token"] == "pick"


@pytest.mark.parametrize("tool,kind", [("AskUserQuestion", "question"), ("Edit", "approval")])
def test_sdk(tool, kind):
    state = dict(prompt=dict(tool_name=tool, title="提示\n详情", token="sdk", choices=[dict(name="允许"), dict(label="拒绝")]))
    check(pair("claude", state)[0], kind, "提示", "", "详情", "none", ["允许", "拒绝"])
    assert answer("claude", state, option_key="2") == dict(id="session", token="sdk", choice_index=1)


def test_claude_actions():
    state = dict(actions=[dict(name="继续", token="t")])
    check(pair("claude", state)[0], "approval", "Claude 等你选", "", "", "none", ["继续"])
    assert answer("claude", state, option_key="1") == dict(id="session", token="t")


@pytest.mark.parametrize("app", ["codex", "deepseek"])
def test_full_label(app):
    label = "长" * 250
    row = dict(id="card", callId="call", questions=[dict(id="q", options=[dict(label=label)])])
    state = dict(questions=[row])
    card, native = pair(app, state)
    assert native["labels"] == {"q": [label]}
    assert card["questions"][0]["options"][0]["label"] == "长" * 199 + "…"
    result = answer(app, state, option_key="1")["answers"]
    assert result == ({"q": [label]} if app == "codex" else [dict(id="q", selected=[label], custom="")])


def test_id_and_answer_validation():
    q = dict(id="a", options=[dict(label="甲"), dict(label="乙")])
    row = dict(id="row", questions=[q])
    state = dict(questions=[row])
    original = pair("codex", state)[0]["id"]
    assert pair("codex", copy.deepcopy(state))[0]["id"] == original
    row["answer_revision"] = "new"
    assert pair("codex", state)[0]["id"] != original
    del row["answer_revision"]
    q["options"][0]["label"] = "改"
    card, _ = pair("codex", state)
    assert card["id"] != original
    for body, reason in [(dict(option_key="3"), "bad_option"), (dict(option_keys=["1", "2"]), "one_option"),
                         (dict(text="说明"), "no_free_text"), (dict(), "answer_missing")]:
        with pytest.raises(pc.AnswerError) as exc:
            pc.normalize_answers(card, body)
        assert exc.value.reason_code == reason
    row["questions"].append(dict(id="b", isOther=True))
    card, _ = pair("codex", state)
    with pytest.raises(pc.AnswerError) as exc:
        pc.normalize_answers(card, dict(option_key="1"))
    assert exc.value.reason_code == "answers_needed"
    answers = dict(a=dict(keys=["2"], text=""), b=dict(keys=[], text="其他"))
    assert pc.normalize_answers(card, dict(answers=answers)) == answers


def test_latest_checklist():
    empty = dict(role="plan", items=[])
    assert pc.latest_checklist([empty]) is None
    plan = dict(role="plan", items=[dict(text="步骤", status="unknown")], tool="update_plan", time=12)
    assert pc.latest_checklist([dict(role="plan", items=[{}]), plan, empty]) == dict(
        items=[dict(text="步骤", status="pending")], updated=12, source="update_plan")
    assert pc.latest_checklist([plan] + [empty] * 2000) is None


class PendingHttpTests(unittest.TestCase):
    setUp = generic_tests.GenericAnswerHttpTests.setUp
    _call = generic_tests.GenericAnswerHttpTests._call

    def test_pending_route(self):
        path = "/api/agents/testing/answer?t=secret"
        code, state = self._call("GET", "/api/agents/testing/state?id=test-waiting&t=secret")
        self.assertEqual(code, 200)
        approval, question = state["pending"]
        self.assertEqual([approval["kind"], question["kind"]], ["approval", "question"])
        self.assertTrue(state["modes_now"]["can_answer_free_text"])
        body = dict(id="test-waiting", pending_id=approval["id"], option_key="1")
        code, result = self._call("POST", path, body=body)
        self.assertEqual((code, result["text"]), (200, "已允许本次操作"))
        code, result = self._call("POST", path, body=body)
        self.assertEqual((code, result["reason_code"]), (409, "pending_changed"))
        code, result = self._call("POST", path, body=dict(id="test-waiting", pending_id=question["id"],
            answers=dict(plan=dict(keys=["9"]), files=dict(keys=["1"]))))
        self.assertEqual((code, result["reason_code"]), (400, "bad_option"))

    def test_vendor_only(self):
        from agents.base import Agent
        state = dict(questions=[dict(id="p", request_id="desktop-question")])
        card, _ = pair("testing", state)
        with patch.object(Agent, "pending_source", return_value=state):
            code, result = self._call("POST", "/api/agents/testing/answer?t=secret",
                                      body=dict(id="session", pending_id=card["id"], option_key="1"))
        self.assertEqual((code, result["reason_code"]), (409, "answer_in_vendor_app"))

    def test_claude_pending_route(self):
        """12-14 merge: Claude's answer route reads the state afresh and turns the card into its token answer."""
        state = dict(prompt=dict(title="请求修改\na.txt", choices=[
            dict(name="Allow", label="允许", token="tok-allow"), dict(name="Deny", label="拒绝", token="tok-deny")]))
        card, _ = pair("claude", state)
        reads, chosen = [], []
        self.server.machine["apps"].append("claude")
        self.server.claude = SimpleNamespace(
            sdk=None,
            state=lambda tid, fresh=False, silent=False: reads.append((tid, fresh, silent)) or copy.deepcopy(state),
            choose=lambda tid, token, value=None, silent=False: chosen.append((tid, token, silent)) or {"ok": True})
        path = "/api/agents/claude/answer?t=secret"
        with patch("agents.claude._own_turn_running", return_value=False):
            code, result = self._call("POST", path, body=dict(id="session", pending_id=card["id"], option_key="2"))
            self.assertEqual((code, result), (200, {"ok": True}))
            self.assertEqual((reads, chosen), ([("session", True, False)], [("session", "tok-deny", False)]))
            state["prompt"]["title"] = "请求修改\nb.txt"
            code, result = self._call("POST", path, body=dict(id="session", pending_id=card["id"], option_key="1"))
            self.assertEqual((code, result["reason_code"]), (409, "pending_changed"))
            self.assertEqual(len(chosen), 1)
