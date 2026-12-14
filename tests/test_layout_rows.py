import json
from pathlib import Path
from types import SimpleNamespace

import chat_history
import console_layout as layout
from test_static_cache import http_server


STATE = {"pinned": ["codex:a", "claude:b"], "groups": [{"items": ["codex:c", "codex:a"]}],
         "docked": {"claude:d": "codex:a"}}
CATALOG = [{"app": app, "id": cid, "title": cid} for app, cid in
           [("codex", "a"), ("claude", "b"), ("codex", "c"), ("claude", "d"), ("codex", "e")]]


def test_keys():
    assert layout.layout_keys(STATE) == ["codex:a", "claude:b", "codex:c", "claude:d"]
    keys = [f"codex:{i}" for i in range(700)]
    assert layout.layout_keys({"pinned": keys}) == keys[:600]


def test_rows():
    rows = layout.layout_rows(STATE, CATALOG, ["codex"])
    assert rows == {"codex:a": chat_history.conversation_row(CATALOG[0]),
                    "codex:c": chat_history.conversation_row(CATALOG[2])}
    rows["codex:a"]["title"] = "changed"
    assert CATALOG[0]["title"] == "a"
    assert "codex:c" not in layout.layout_rows(STATE, CATALOG[:2], ["codex"])


def test_live_status():
    def running(rows):
        return [dict(row, status="running") for row in rows]
    rows = layout.layout_rows(STATE, CATALOG, ["codex"], running)
    assert [row["status"] for row in rows.values()] == ["running", "running"]


def test_revision_fields():
    rev = layout.layout_revision(STATE)
    assert rev == layout.layout_revision(dict(STATE, updated_at=123))
    assert rev == layout.layout_revision(dict(STATE, meta_cache={"codex:a": {}}))
    assert rev != layout.layout_revision(dict(STATE, pinned=STATE["pinned"][::-1]))


def test_store_revision(tmp_path, monkeypatch):
    store = layout.ConsoleLayoutStore(tmp_path / "layout")
    store.apply({"layout": {}})
    calls = []
    read = Path.read_text

    def counted(path, **kwargs):
        calls.append(path)
        return read(path, **kwargs)

    monkeypatch.setattr(Path, "read_text", counted)
    rev = store.revision()
    assert rev == store.revision()
    assert calls == [store.path]
    store.apply({"layout": {"pinned": ["codex:a"]}})
    assert rev != store.revision()


def test_layout_and_status_http(http_server):
    server, get = http_server
    store = server.console_layout
    state = store.apply({"layout": {"pinned": ["codex:a"]}})
    assert state.pop("undo_token").startswith("und_")  # only the write reply carries it (12-14 D2)
    server.history = SimpleNamespace(catalog=lambda: CATALOG, revision=lambda watch: 42)
    server.tasks = SimpleNamespace(apply_status=lambda rows: rows)

    def fetch(path):
        status, _, body = get(path)
        assert status == 200
        return json.loads(body)

    assert fetch("/api/console/layout") == state
    assert fetch("/api/console/layout?rows=1") == dict(state, rows={"codex:a": chat_history.conversation_row(CATALOG[0])},
                                                       revision=store.revision())
    status = fetch("/api/status")
    assert status["layout_revision"] == store.revision()
    assert isinstance(status["layout_revision"], int)
    assert {"list_revision", "ui_version", "chat"} <= status.keys()

    def unavailable():
        raise chat_history.HistoryError("test")

    server.history.catalog = unavailable
    assert fetch("/api/console/layout?rows=1") == dict(state, rows={}, revision=store.revision())


def test_group_rows_match_list_and_overlay_only_fresh_status(monkeypatch):
    import activity
    import time

    catalog = [
        dict(app="codex", id="a", title="A", path="internal"),
        dict(app="claude", id="b", title="B", cli="internal"),
        dict(app="codex", id="c", title="C"),
        dict(app="codex", id="e", title="not grouped"),
    ]
    seen = []
    def summary(item):
        seen.append(item['id'])
        return dict(status='idle', preview='摘要'+item['id'], step='', turn_started=0)

    monkeypatch.setattr(chat_history.chats, "summary", summary)
    now = int(time.time()*1000)
    tasks = SimpleNamespace(live={
        "a": dict(source="desktop", observed_at=now, running=True, pending=1),
        "c": dict(source="desktop", observed_at=now-60000, running=True),
    })
    rows = layout.layout_rows(STATE, catalog, ['codex','claude'],
                              lambda r: activity.TaskCenter.apply_status(tasks,r))
    assert seen == ['a','b','c']
    assert rows['codex:a']['status'] == 'waiting'
    assert rows['codex:c']['status'] == 'idle'
    assert rows['claude:b']['preview'] == '摘要b'
    assert rows['claude:b']['status'] == 'idle'
    assert 'path' not in rows['codex:a'] and 'cli' not in rows['claude:b']
    assert 'status' not in catalog[0]


def test_missing_transcript_does_not_break_group(monkeypatch):
    def summary(item):
        if item['id']=='a':
            raise FileNotFoundError('moved')
        return dict(status='waiting',preview='')
    monkeypatch.setattr(chat_history.chats,'summary',summary)
    rows=layout.layout_rows(STATE, CATALOG, ['codex'])
    assert rows['codex:a']['status']=='unknown'
    assert rows['codex:c']['status']=='waiting'
