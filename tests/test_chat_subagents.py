import json
import sqlite3
from types import SimpleNamespace

import remote
from contextlib import closing

import chats
from agents import antigravity, claude, codex, registry
from chat_history import History


def field(number, value):
    def varint(n):
        encoded = bytearray()
        while n >= 128:
            encoded.append((n & 127) | 128)
            n >>= 7
        encoded.append(n)
        return encoded

    return bytes(varint(number * 8 + 2) + varint(len(value)) + value)


def page(app, tid, offset=0, limit=1):
    handler = object.__new__(remote.Handler)
    handler.server = SimpleNamespace(machine={"apps": [app]}, cfg={"token": "test"}, history=History())
    handler.headers = {"X-Teleply-Protocol": "2"}
    handler.path = f"/api/chats/children?app={app}&id={tid}&offset={offset}&limit={limit}&t=test"
    responses = []
    handler._send = lambda code, body, *args: responses.append((code, json.loads(body)))
    handler.do_GET()
    code, body = responses[0]
    assert code == 200, body
    return body


def readonly(agent, tid):
    caps = agent.capabilities_now(None, tid)["capabilities"]
    assert caps["send_modes"] == []
    assert not any(caps[key] for key in ("stop", "approve", "answer", "settings"))


def test_workflow_children(tmp_path, monkeypatch):
    agent = registry.get("antigravity")
    def item(tid, meta=b"", **values):
        return dict(conversation_id=tid, raw_summary=field(1, b"worker") + field(17, meta), **values)
    rows = [item("root", field(6, b"root")), item("a", nesting_depth=1, parent_conversation_id="root"),
            item("b", field(12, field(1, field(1, b"a"))) + field(8, field(2, b"role")),
                 agent_name="worker", nesting_depth=0),
            item("c", field(6, b"root")), item("d", field(5, b"a")), item("orphan", agent_name="alone"),
            item("loop", field(5, b"cycle")), item("cycle", field(5, b"loop")),
            dict(conversation_id="broken", raw_summary=b"\xff")]
    db = tmp_path / "summaries.sqlite"
    monkeypatch.setattr(antigravity, "_db_path", lambda: db)
    columns = ("conversation_id", "raw_summary", "nesting_depth", "parent_conversation_id", "agent_name")
    with closing(sqlite3.connect(db)) as con:
        con.execute("create table conversation_summaries (" + ", ".join(columns) + ")")
        con.executemany("insert into conversation_summaries values (?,?,?,?,?)",
                        [tuple(row.get(k) for k in columns) for row in rows])
        con.commit()
    assert {r["id"] for r in agent.catalog_entries(10)} == {"root", "broken"}
    result = page(agent.id, "root", 1, 2)
    assert result["total"] == 4
    assert [(k["title"], k["parent"], k["readable"]) for k in result["items"]] == [
        ("role", "root", True), ("worker", "root", True)]
    assert {v["id"] for v in agent.notify_conversations(20)[0]} == {"root", "broken"}
    readonly(agent, "b")


def test_workflow_parent_whitespace_and_long_titles():
    row = dict(conversation_id="root", parent_conversation_id="  ")
    assert not antigravity._is_child(antigravity._item_of(row))
    text = b"first\n" + b"x" * 140
    for summary in (field(1, text), field(17, field(8, field(2, text)))):
        kid = antigravity._item_of(dict(row, conversation_id="kid", parent_conversation_id=" root ",
                                        raw_summary=summary))
        assert kid["_parent_id"] == "root"
        assert kid["title"] == "first " + "x" * 113 + "…"


def test_codex_children(tmp_path, monkeypatch):
    db = tmp_path / "state_1.sqlite"
    monkeypatch.setattr(chats, "CODEX_HOME", tmp_path)
    rollout = tmp_path / "rollout.jsonl"
    records = [dict(type="event_msg", payload=dict(type="user_message", message="test input")),
               dict(type="event_msg", payload=dict(type="task_complete"))]
    rollout.write_text("".join(json.dumps(r) + "\n" for r in records))
    with closing(sqlite3.connect(db)) as con:
        con.execute("create table threads(id, archived, thread_source, source, attached_thread_parent_id,"
                    " agent_path, agent_nickname, title, cwd, rollout_path, updated_at)")
        for tid, kind, parent, side, updated in [
            ("main", "", "", "", 1), ("side", "", "", "main", 2),
            ("a", "subagent", "main", "", 3), ("b", "subagent", "a", "", 4),
            ("hidden", "guardian_review", "", "", 5), ("exec", "", "", "", 6),
            ("archived", "", "", "", 7), ("orphan", "subagent", "archived", "", 8),
            ("cycle", "subagent", "cycle", "", 9)]:
            source = json.dumps({"subagent": {"thread_spawn": {"parent_thread_id": parent}}}) if parent else tid
            con.execute("insert into threads values(?,0,?,?,?,?,?,?,?,?,?)",
                        (tid, kind, source, side, "/role", "worker", tid, "", str(rollout), updated))
        prefix = "\\\\?\\"
        con.execute("update threads set cwd=?, rollout_path=?, agent_path='', agent_nickname='', title=? where id='b'",
                    (prefix + str(tmp_path), prefix + str(rollout), "first\n" + "x" * 140))
        con.execute("update threads set archived=1 where id='archived'")
        con.commit()
    agent = registry.get("codex")
    with_cache = codex._rollout_state.cache_info()
    tops = agent.catalog_entries(20)
    # The plain and extended spellings of the same rollout share one status read.
    assert codex._rollout_state.cache_info().misses - with_cache.misses == 1
    assert [r["id"] for r in tops] == ["main"]
    assert tops[0]["updated"] == 4000
    assert [(c["id"], c["kind"]) for c in tops[0]["children"]] == [
        ("side", "side_chat"), ("b", "subagent"), ("a", "subagent")]
    first = tops[0]["children"][1]
    assert (first["cwd"], first["folder"]) == (str(tmp_path), tmp_path.name)
    assert first["title"] == "first " + "x" * 113 + "…"
    assert first["status"] == "idle"
    now = agent.capabilities_now(None, "b")
    assert now["capabilities"]["kill_command"] is False
    assert now["notes"]["kill_command"] == now["notes"]["stop"]
    hits = codex._rollout_state.cache_info().hits
    result = page(agent.id, "main", 2)
    assert result["total"] == 3
    assert codex._rollout_state.cache_info().hits > hits
    kid = result["items"][0]
    assert kid["status"] == "idle"
    assert agent.read("a")["messages"][0]["text"] == "test input"
    assert (kid["id"], kid["title"], kid["readable"]) == ("a", "role · worker", True)
    readonly(agent, "b")
    assert not any(row["id"] in {"a", "b"} for row in agent.notify_conversations(20)[0])


def test_claude_children(tmp_path, monkeypatch):
    parent = dict(app="claude", id="main", title="main", updated=0)
    transcript = tmp_path / "cli.jsonl"
    transcript.touch()
    monkeypatch.setattr(chats, "claude_sessions", lambda limit: [parent])
    monkeypatch.setattr(chats, "claude_transcript", lambda item: transcript)
    directory = tmp_path / "cli" / "subagents"
    agent = registry.get("claude")
    assert page(agent.id, "main")["total"] == 0
    directory.mkdir(parents=True)
    record = dict(type="user", isSidechain=True, message=dict(content="test prompt"))
    for name in ("a", "b"):
        (directory / f"agent-{name}.jsonl").write_text(json.dumps(record) + "\n")
    (directory / "agent-a.meta.json").write_text(json.dumps(dict(description="test role", finished=True)))
    kids = agent.catalog_entries(2)[0]["children"]
    hits = claude._child_files.cache_info().hits
    assert page(agent.id, "main", 1)["items"][0]["id"] == kids[1]["id"]
    assert claude._child_files.cache_info().hits > hits
    assert {(k["title"], k["status"]) for k in kids} == {("test role", "idle"), ("test prompt", "running")}
    tid = kids[0]["id"]
    readonly(agent, tid)
    assert agent.read(tid)["messages"][0]["text"] == "test prompt"
    assert History().conversation(agent.id, tid)["messages"][0]["text"] == "test prompt"
    (directory / "agent-a.meta.json").write_text(json.dumps(dict(description="updated role")))
    assert {k["title"] for k in agent.catalog_entries(2)[0]["children"]} == {"updated role", "test prompt"}


def test_claude_cache_retains_more_than_64_sessions(tmp_path):
    for index in range(65):
        claude._child_files(tmp_path / str(index), 0, ())
    hits = claude._child_files.cache_info().hits
    for index in range(65):
        claude._child_files(tmp_path / str(index), 0, ())
    assert claude._child_files.cache_info().hits - hits == 65


def test_search_stays_in_app(monkeypatch):
    history = History()
    def family(app):
        kid = dict(app=app, id="kid", title="match", status="running", updated=5,
                   kind="subagent", readable=True)
        return dict(app=app, id="root", title="root", updated=5, children=[kid])
    families = [family(app) for app in ("codex", "claude")]
    stray = dict(families[1]["children"][0], id="stray")
    monkeypatch.setattr(history, "_load", lambda: (families, [stray]))
    monkeypatch.setattr(chats, "summary", lambda item: dict(status="idle", preview=""))
    rows = history.conversations(app="codex", query="match")["items"]
    assert [(r["app"], r["id"]) for r in rows] == [("codex", "kid")]
    row = history.conversations(app="codex")["items"][0]
    assert (row["child_count"], row["child_running"], row["children"][0]["readable"]) == (1, 1, True)
