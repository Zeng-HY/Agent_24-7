from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

import chats
import delegations
import linked
from test_unified_routes import call_api


@pytest.fixture
def ctx(tmp_path):
    rows = {}
    parent = ("codex", "parent")
    history = SimpleNamespace(catalog=lambda: list(rows.values()), revision=lambda: len(rows))
    calls = []

    def fields(*k, cache_only=False):
        calls.append(cache_only)
        return dict(checklist=[1, 2], conclusion="结果", file_path="digest.md")

    service = SimpleNamespace(fields=fields, get=lambda *k: dict(text="短摘要" * 2000))
    server = SimpleNamespace(
        history=history,
        tasks=SimpleNamespace(apply_status=lambda rows: rows),
        digests=service,
        delegations=delegations.Delegations(tmp_path / "r.sqlite"),
        cfg={"token": "secret"},
        log=Mock(),
        codex=Mock(),
    )
    manager = server.linked = linked.Linked(server, tmp_path)
    handler = SimpleNamespace(server=server, _touch_target=parent)

    def add(i):
        key = str(i)
        rows[key] = dict(app="codex", id=key, updated=i, status="running", title="[遥应·测试")
        server.delegations.link(parent, ("codex", key), "side_chat")

    def send(**kwargs):
        body = dict({"text": "原话"}, **kwargs)
        pending = manager.prepare(handler, "", body)
        return pending, body["text"]

    add(1)
    add(2)
    return SimpleNamespace(m=manager, rows=rows, add=add, send=send, server=server, parent=parent, calls=calls)


def test_first_send_attaches(ctx):
    pending, text = ctx.send()
    rest, blocks = chats.split_teleply_blocks(text)
    assert rest == "原话" and text.startswith(linked.OPEN) and text.endswith(rest)
    assert [b["kind"] for b in blocks] == ["挂靠清单"]
    assert pending["info"] == dict(count=2, chars=len(text) - 4, mode="manifest", auto=True)


def test_no_change_no_attach(ctx):
    ctx.m.commit(ctx.send()[0])
    assert ctx.send() == (None, "原话")


def test_change_rules(ctx):
    ctx.m.commit(ctx.send()[0])
    ctx.add(3)
    pending, text = ctx.send()
    assert "新增 1" in text
    ctx.m.commit(pending)
    ctx.rows["1"]["status"] = "idle"
    pending, text = ctx.send()
    assert "完成 1" in text
    ctx.m.commit(pending)
    ctx.rows["2"]["updated"] += 1
    assert ctx.send()[0] is None
    ctx.rows["1"]["updated"] += 1
    ctx.m.commit(ctx.send()[0])
    ctx.server.delegations.unlink("codex", "1")
    assert ctx.send()[0]


def test_skip_cases(ctx):
    for args in [
        dict(silent=True),
        dict(plan_id="p"),
        dict(text=" /compact"),
        dict(text=" "),
        dict(linked=[]),
    ]:
        assert ctx.send(**args) == (None, args.get("text", "原话"))
    ctx.m.set_default(False)
    assert ctx.send() == (None, "原话")
    ctx.m.set_default(True)
    ctx.m.set_off(*ctx.parent, True)
    assert ctx.send() == (None, "原话")


def test_explicit(ctx):
    pending, text = ctx.send(linked=[dict(app="codex", id=i) for i in ("1", "9")], linked_mode="digest")
    assert pending["info"]["auto"] is False and pending["info"]["count"] == 1
    assert "短摘要" in text and pending["info"]["chars"] <= 4000
    assert len(pending["states"]) == 2


def test_limits(ctx):
    for i in range(3, 10):
        ctx.add(i)
    ctx.calls.clear()
    pending, text = ctx.send()
    assert ctx.calls == [False] * 6 + [True] * 3  # lines past the block only read cached digests
    block = text.split("\n\n")[0]
    assert "清单 1/2" in block and "结论：结果" not in block  # all nine are running, so no conclusion
    assert pending["info"]["count"] == 6 and block.endswith(linked.CLOSE)
    assert "［遥应·测试" in block and len(block) <= 1200
    assert max(map(len, block.splitlines())) <= 170
    path = Path(block.split("另有 3 个，完整清单见 ")[1].splitlines()[0])
    assert len(path.read_text(encoding="utf8").splitlines()) == 9
    assert ctx.send(text="字" * chats.MAX_TEXT)[0] is None


def test_retry(ctx):
    result = ctx.send(request_id="retry")
    ctx.add(3)
    assert ctx.send(request_id="retry") == result


def test_http(ctx, monkeypatch):
    monkeypatch.setattr(chats, "find", lambda *a: dict(app="codex", id="parent"))
    ctx.server.codex.send.return_value = {"ok": True}
    path = "/api/agents/codex/send"
    body = dict(id="parent", text="原话", request_id="r1")
    code, response = call_api(ctx.server, "POST", path, body)
    assert code == 200 and response["linked"]["count"] == 2
    assert ctx.server.codex.send.call_args.args[0]["text"].startswith(linked.OPEN)
    assert ctx.send()[0] is None
    ctx.add(3)
    ctx.server.codex.send.return_value = {"ok": False, "error": "x"}
    code, response = call_api(ctx.server, "POST", path, dict(body, request_id="r2"))
    assert response["error"] == "x" and "linked" not in response
    assert "新增 1" in ctx.send()[1]


def test_routes(ctx):
    preview = "/api/console/linked-preview?app=codex&id=parent"
    settings = "/api/console/linked-settings"

    def api(method, path, body=None, protocol=2):
        return call_api(ctx.server, method, path, body, protocol=protocol)

    code, result = api("GET", preview)
    assert code == 200 and result["auto_attach"] and len(result["items"]) == 2
    assert not ctx.m.path.exists()
    assert api("POST", settings, dict(default=False))[1] == dict(default=False, off=False)
    assert api("GET", preview)[1]["text"] is None
    params = dict(app="codex", id="parent", off=True)
    assert api("POST", settings, params)[1]["off"]
    assert api("GET", settings + "?app=codex&id=parent")[1]["off"]
    assert api("GET", settings + "?app=antigravity&id=p", protocol=1)[0] == 404


def test_preview_marks_fresh(ctx):
    def marks():
        code, result = call_api(ctx.server, "GET", "/api/console/linked-preview?app=codex&id=parent")
        assert code == 200
        return {r["id"]: r["fresh"] for r in result["items"]}

    assert marks() == {"1": True, "2": True}
    ctx.m.commit(ctx.send()[0])
    assert marks() == {"1": False, "2": False}
    ctx.rows["1"]["status"] = "idle"
    assert marks() == {"1": True, "2": False}
