from types import SimpleNamespace

import pytest

import app_paths
import chats
import claude_control
import claude_headless
import codex_control
from agents.base import choose_send
from agents.claude import ClaudeAgent


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    monkeypatch.setattr(app_paths, "DATA", tmp_path)


@pytest.mark.parametrize("route, intent, expected, want, reason", [
    ("hook","auto",None,"steer",""), ("hook","after_turn",None,"queued","after_turn"),
    ("headless","auto",None,"queued","backend_session"), ("idle","auto","turn-1","send","turn_ended"),
    ("idle","after_turn",None,"send","after_turn_idle"), ("ended","auto",None,"send","turn_ended")])
def test_claude_send(route, intent, expected, want, reason, monkeypatch, tmp_path):
    import agents.claude as module
    agent = ClaudeAgent()
    item = {"id":"tid", "cli":"cli", "cwd":str(tmp_path)}
    bridge = codex_control.Bridge()
    bridge.data_root = tmp_path
    controller = claude_control.Controller.__new__(claude_control.Controller)
    controller.hooks = object()
    controller.sdk = None
    hook = route in ("hook","ended")
    monkeypatch.setattr(controller,"_hook_status",lambda item: {"running":hook, "anchor":"turn-1"})
    monkeypatch.setattr(claude_headless,"is_alive",lambda cli:route=="headless")
    monkeypatch.setattr(chats,"conv_path",lambda item:None)
    monkeypatch.setattr(chats,"find",lambda *args:item)
    monkeypatch.setattr(module,"_is_btw_session",lambda tid:False)
    monkeypatch.setattr(agent,"_owned_sdk",lambda *args:None)
    monkeypatch.setattr(agent,"_hook_bridge",lambda h:None)
    calls=[]
    def steer(*args, **kwargs):
        if route=="ended":
            raise claude_control.TurnEnded()
        bridge._begin(body["request_id"],"tid",body)
        calls.append("steer")
        return {"ok":True}
    def ordinary(h,item,tid,text,images,body,**kw):
        bridge._begin(body["request_id"],tid,body)
        calls.append("send")
        return {"ok":True}
    def queue(h,item,tid,text,images,body,**kw):
        bridge._begin(body["request_id"],tid,body)
        calls.append("queued")
        return {"queued":True}
    monkeypatch.setattr(controller,"send_steer",steer)
    monkeypatch.setattr(claude_headless,"send_existing_headless",ordinary)
    monkeypatch.setattr(agent,"_hook_queue_send",queue)
    monkeypatch.setattr(agent,"_with_server_ms",lambda h,s,r:r)
    results=[]
    h=SimpleNamespace(server=SimpleNamespace(claude=controller,codex=bridge),headers={},_json=results.append)
    body=dict(id="tid", text="hello", request_id="send-request-001", draft_id="draft", silent=True,intent=intent)
    if expected:
        body["expected_turn"]=expected
    agent.http_send(h,body)
    agent.http_send(h,body)
    assert results[0]==results[1]
    assert results[0]["delivered_as"]==want and results[0]["reason_code"]==reason
    if route=="headless":
        assert claude_headless._queue_path("cli").is_file()
        assert claude_headless.cancel_next_turn("cli",body["request_id"])
    else:
        assert calls==[want]


def test_ledger(tmp_path):
    ledger=codex_control.Bridge()
    ledger.data_root=tmp_path
    body={"draft_id":"d","text":"hello"}
    ledger._begin("request-first","tid",body)
    ledger._begin("request-second","tid",body)
    ledger._finish("request-first", {"ok":True,"delivered_as":"send","evidence":{"message_id":"u-1"}})
    codex_control.reject_delivery(ledger,"request-second",chats.InputNotSubmitted("尚未发出"))
    rec=ledger.receipt("tid","request-second")
    assert rec["attempts"]==2 and rec["retryable"] and rec["last_error_text"]=="尚未发出"
    assert rec["last_error_code"]=="input_not_ready"
    agent=ClaudeAgent()
    agent._server=SimpleNamespace(codex=ledger)
    assert agent.message_request_ids("tid")=={"u-1":"request-first"}
    assert agent.message_request_ids("other")=={}


def test_waiting_and_idle():
    body={"intent":"after_turn"}
    assert choose_send(body,True,waiting=True,name="Codex")["text"]=="Codex在等你批准，这条排在批准之后"
    assert choose_send(body,False)["reason_code"]=="after_turn_idle"
    assert choose_send({"intent":"auto"},True,name="DeepSeek")["delivered_as"]=="steer"


def test_codex_routes():
    from test_codex_apptools import AppToolsBridgeTests, TID
    fixture = AppToolsBridgeTests()
    fixture.setUp()
    try:
        for i, (status, intent, mode, reason) in enumerate((
                ({"type": "active"}, "auto", "steer", ""),
                ({"type": "active", "activeFlags":["waitingOnApproval"]}, "auto", "queued", "waiting_approval"),
                ({"type":"idle"}, "after_turn", "send", "after_turn_idle"))):
            fixture.pipe_status = status
            body = {"id": TID, "text": "message", "request_id": f"req-reroute-{i}", "intent": intent}
            result = fixture.bridge.send(body, route_intent=True)
            assert (result["delivered_as"], result["reason_code"]) == (mode, reason)
            if reason=="waiting_approval":
                assert result["text"] == "Codex在等你批准，这条排在批准之后"
    finally:
        fixture.doCleanups()


def test_deepseek_route(monkeypatch,tmp_path):
    import deepseek_control
    from unittest.mock import Mock
    client = Mock()
    client.call.return_value = {"accepted":True}
    bridge = deepseek_control.Bridge(client, str(tmp_path))
    monkeypatch.setattr(bridge, "find", lambda sid: {})
    monkeypatch.setattr(bridge, "state", lambda sid: {"status":"running", "turn_id":"one"})
    body = {"id":"session", "text":"message", "request_id":"a"*32, "intent":"auto"}
    assert bridge.send_planned(body)["delivered_as"] == "steer"
    assert client.call.call_args.args[1]["request"]["mode"] == "steer"


def test_legacy_steer_keeps_picture(tmp_path, monkeypatch):
    import agents.claude as module
    agent=ClaudeAgent()
    bridge=codex_control.Bridge()
    bridge.data_root=tmp_path
    image={"app":"claude","original_size":10}
    monkeypatch.setattr(bridge,"attachment",lambda ident, tid:image)
    monkeypatch.setattr(bridge,"_write_meta",lambda meta:None)
    monkeypatch.setattr(agent,"_queue_images",lambda *args:["[附图] picture.png"])
    monkeypatch.setattr(module,"_is_btw_session",lambda tid:False)
    monkeypatch.setattr(chats,"find",lambda *args:{"id":"tid","cli":"cli"})
    monkeypatch.setattr(agent,"_with_server_ms",lambda h,s,r:r)
    calls=[]
    def steer(tid,text,turn,rid,**kw):
        calls.append(text)
        return {"ok":True}
    controller=SimpleNamespace(delivery_plan=lambda *args:{"route":"hook","running":True,"turn":"one"},send_steer=steer)
    replies=[]
    h=SimpleNamespace(server=SimpleNamespace(claude=controller,codex=bridge),headers={},_json=replies.append)
    agent.http_legacy_post(h,"steer",{"id":"tid","text":"picture","attachments":["i"],"request_id":"legacy-image-123"})
    assert calls==["picture\n\n[附图] picture.png"]
    assert replies[0]["delivered_as"]=="steer" and image["used"]


def test_cancel(tmp_path,monkeypatch):
    from agents.antigravity import AntigravityAgent
    bridge=codex_control.Bridge()
    bridge.data_root=tmp_path
    server=SimpleNamespace(codex=bridge)
    replies=[]
    h=SimpleNamespace(server=server,_json=lambda data,status=200:replies.append((status,data)))
    item={"id":"tid","cli":"abc"}
    monkeypatch.setattr(chats,"find",lambda *args:item)
    rid="request-cancel-1"
    body={"request_id":rid,"id":"tid","action":"cancel"}
    bridge._begin(rid,"tid",{"draft_id":"d"})
    claude_headless.enqueue_next_turn(server,item,"abc","tid","test",[],rid)
    ClaudeAgent().http_post(h,"queue",body)
    assert replies[-1]==(200,{"ok":True,"state":"cancelled"})
    ClaudeAgent().http_post(h,"queue",body)
    assert replies[-1]==(409,{"reason_code":"already_sent"})
    AntigravityAgent().http_post(h,"queue",body)
    assert replies[-1]==(400,{"reason_code":"cancel_unsupported"})


def test_quiet_state_tracks_process(tmp_path, monkeypatch):
    controller=claude_control.Controller(catalog_path=tmp_path/"catalog")
    item={"app":"claude","id":"tid","cli":"quiet","cwd":str(tmp_path),"path":tmp_path/"absent"}
    monkeypatch.setattr(claude_control,"settings",lambda item:{})
    monkeypatch.setattr(chats,"summary",lambda item:{"status":"running"})
    monkeypatch.setattr(chats,"conv_path",lambda item:None)
    proc=SimpleNamespace(pid=123,poll=lambda:0)
    monkeypatch.setattr(claude_headless,"_ACTIVE_PROCS",{"quiet":proc})
    monkeypatch.setattr(claude_headless,"_ACTIVE_CLIS",{"quiet"})
    monkeypatch.setattr(claude_headless,"_ACTIVE_PIDS",{123})
    state=controller._quiet_state("tid",item)
    assert not state["running"] and state["modes_now"]["enter"]=="send"
    proc.poll=lambda:None
    claude_headless._ACTIVE_PROCS["quiet"]=proc
    state=controller._quiet_state("tid",item)
    assert state["running"] and state["modes_now"]["enter"]=="queued" and state["stop_token"]


def test_evidence_from_transcript(tmp_path,monkeypatch):
    ledger=codex_control.Bridge()
    ledger.data_root=tmp_path
    ledger._begin("request-match-01","tid",{"text":"hello"})
    ledger._finish("request-match-01",{"offset":5,"ok":True})
    path=tmp_path/"log"
    monkeypatch.setattr(chats,"find",lambda *args:{"path":path})
    monkeypatch.setattr(chats,"conv_path",lambda item:path)
    monkeypatch.setattr(chats,"claude_delivery_match",lambda *args:{"stage":"received","uuid":"u-1"}, raising=False)
    agent=ClaudeAgent()
    agent._server=SimpleNamespace(codex=ledger)
    aliases=agent.resolve_aliases(agent._server,"tid",["request-match-01"])
    assert aliases["request-match-01"]["message_id"]=="u-1"
    assert agent.message_request_ids("tid")=={"u-1":"request-match-01"}


def test_codex_cancel(monkeypatch):
    from test_codex_apptools import AppToolsBridgeTests, TID
    from agents.codex import CodexAgent
    fixture = AppToolsBridgeTests()
    fixture.setUp()
    try:
        fixture.pipe_status = {"type": "active"}
        rid = "req-cancel-queued"
        fixture.bridge.send({"id": TID, "request_id": rid, "intent": "after_turn", "text": "hello"}, route_intent=True)
        agent = CodexAgent()
        monkeypatch.setattr(agent, "_backend", lambda bridge: ("apptools", fixture.bridge))
        replies = []
        h = SimpleNamespace(server=SimpleNamespace(codex=fixture.legacy),
                            _json=lambda data, status=200: replies.append((data,status)))
        cancel = {"id":TID, "action":"cancel", "request_id":rid}
        agent.http_queue(h, cancel)
        assert replies[-1] == ({"ok":True,"state":"cancelled"},200)
        agent.http_queue(h, cancel)
        assert replies[-1] == ({"reason_code":"already_sent"},409)
    finally:
        fixture.doCleanups()
