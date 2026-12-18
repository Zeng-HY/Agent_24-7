"""The desktop inbox must be cheap even when the history contains years of transcripts."""
import pytest

import chat_history
import chats
from agents import antigravity, registry


def row(i, app='deepseek', status='waiting', **extra):
    return dict(app=app, id=str(i), title='任务 ' + str(i), updated=i, status=status, path='private', **extra)


@pytest.fixture
def inbox(monkeypatch):
    def no_summary(*args, **kwargs):
        raise AssertionError('inbox must not read transcript tails')

    history = chat_history.History(warm=False, refresh=False)
    monkeypatch.setattr(history, 'watch', lambda: None)
    monkeypatch.setattr(chats, 'summary', no_summary)
    monkeypatch.setattr(chats, 'summary_for', no_summary)
    monkeypatch.setattr(antigravity, '_last_tool_name', no_summary)
    return history


def test_cross_app_waiting_pages(inbox, monkeypatch):
    # Some children would not fit on the parent's first page. Neither an invisible
    # assistant nor a read-only metadata field should leak into the result.
    parent = row(20, status='idle', children=[
        *[row(i, status='idle') for i in range(31, 51)],
        row(8, kind='subagent', parent='20'), row(10, readable=False), row(11, 'claude')])
    original = [parent, row(7, 'codex', 'idle'), row(6), row(5), row(4), row(3), row(2), row(1)]
    monkeypatch.setattr(inbox, '_load', lambda: (original, [row(9), row(6)]))

    def live(rows):
        for r in rows:
            if r['id'] == '7':
                r['status'] = 'waiting'
            if r['id'] == '5':
                r['status'] = 'idle'
        return rows

    def fetch(cursor=''):
        return inbox.conversations(apps=['deepseek','codex'], limit=5, cursor=cursor, status='waiting',
                                   status_resolver=live, flat_waiting=True)

    first = fetch()
    second = fetch(first['next_cursor'])
    assert first['total'] == 8 and first['has_more'] and not second['has_more']
    rows = first['items'] + second['items']
    assert [r['id'] for r in rows] == list('98764321')
    assert rows[1]['parent'] == '20'
    assert all('path' not in r and r['status'] == 'waiting' for r in rows)
    assert original[1]['status'] == 'idle' and original[3]['status'] == 'waiting'


def test_only_observed_prompts(inbox, monkeypatch):
    monkeypatch.setattr(inbox, '_load', lambda: ([row(1,'claude','idle'), row(2,'antigravity','running'),
                                                 row(3,'antigravity','waiting')], []))
    monkeypatch.setattr(antigravity, '_cached_waiting', lambda tid, seconds: tid == '2')
    monkeypatch.setattr(type(registry.get('claude')), '_overlay_sdk_status', lambda self, tid, info: {'status': 'waiting'})
    pending = inbox.conversations(apps=['claude','antigravity'], flat_waiting=True, status='waiting')
    assert [r['id'] for r in pending['items']] == ['2','1']
    with pytest.raises(chat_history.HistoryError):
        inbox.conversations(flat_waiting=True, status='waiting')

def test_inbox_endpoint_includes_pending_child_with_idle_parent(inbox, monkeypatch):
    from test_chats_visible_apps import RouteTests

    parent = row(2, status='idle', children=[row(3, kind="side_chat", parent="2")])
    monkeypatch.setattr(inbox, '_load', lambda: ([parent], [row(1)]))
    status, body = RouteTests().call(
        "/api/chats?app=all&status=waiting&flat=1&limit=100&t=secret", protocol=2, history=inbox)
    assert status == 200
    assert body['total'] == 2 and [r['id'] for r in body['items']] == ['3', '1']
    assert all(r['status'] == 'waiting' for r in body['items'])
