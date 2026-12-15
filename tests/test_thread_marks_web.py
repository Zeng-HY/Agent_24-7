from datetime import datetime
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from agents import registry
from test_reading_tools import edge
from test_sidebar_shell_web import chats
from test_web_antigravity import ORIGIN, render_page, serve_static


def child(app, id, kind, title, clock, seconds=False):
    timestamp = datetime.fromisoformat('2026-12-14T' + clock + '+00:00').timestamp()
    return dict(app=app, id=id, kind=kind, title=title, status='idle',
                created_at=int(timestamp * (1 if seconds else 1000)))


@pytest.fixture
def marks(edge):
    children = [
        child('claude', 'n1', 'side_chat', '示例侧问', '10:02:00'),
        child('claude', 'd1', 'manual', '示例拖入', '10:03:30', seconds=True),
        child('codex', 'f1', 'fork', '示例分叉', '10:05:00'),
        dict(child('claude', 's1', 'subagent', '示例子代理', '10:02:00'), source='native'),
        child('codex', 'e1', 'side_chat', '示例早期侧问', '09:00:00'),
    ]
    rows = chats([('codex', 'idle'), ('claude', 'idle')])
    rows[1].update(children[0])
    rows[0].update(id='c1', children=[rows[1]], child_count=1)
    options = dict(rows=rows, relations=dict(children=children), queries=[], posts=[], fail=False)
    messages = [dict(id=f'm{i}', role='user' if i % 2 else 'assistant', text=f'示例消息{i}',
                     time=f'2026-12-14T10:{minute}:00Z') for i, minute in enumerate(['00','01','03','04'], 1)]
    apps = ['codex', 'claude']
    machine = dict(name='示例设备', apps=apps, agents=registry.manifests_for(apps), voice=False)
    page = edge.new_page(viewport=dict(width=1280, height=800))
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))

    def route(r):
        url = urlsplit(r.request.url)
        path = url.path
        q = parse_qs(url.query)
        if path == '/':
            return r.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
        if serve_static(r, path):
            return
        result = dict(ok=True, items=[], running=False)
        if path == '/api/chats':
            items = [c for c in rows if q.get('app', ['all'])[0] in ('all', c['app'])]
            result = dict(items=items, total=len(items))
        elif path == '/api/chat':
            chat = next(c for c in rows + children if c['id'] == q['id'][0])
            result = dict(chat, messages=messages if chat['id'] == 'c1' else [])
        elif path.endswith('/relations'):
            options['queries'].append(q)
            result = options['relations']
        elif path.endswith('/handback'):
            data = r.request.post_data_json
            options['posts'].append(data)
            if options['fail']:
                return r.fulfill(status=500, json=dict(error='示例错误'))
            ref = dict(kind='handback', **data['from'], mode=data['mode'])
            result = dict(label='示例交回结论', text='示例', chars=2, tokens_est=2, ref=ref)
        elif path.endswith('/linked-preview'):
            result = dict(text='示例清单', chars=4, tokens_est=4, items=[dict(children[0], rel_kind='side_chat')])
        elif path.endswith('/linked-settings'):
            result = dict(default=True, off=False)
        r.fulfill(json=result)

    page.route('**/*', route)
    def open_chat():
        page.goto(ORIGIN + '/?console=1&embedded=1')
        page.locator('.console-conv-row').first.wait_for()
        page.evaluate('c => openConv(c)', rows[0])
        mark(page, 'claude:n1').wait_for()

    try:
        yield page, options, open_chat
    finally:
        page.close()
        assert not errors


def mark(page, key):
    return page.locator(f'#cvMsgs > [data-key="mark:{key}"]')


def keys(page):
    return page.locator('#cvMsgs > [data-key^="m"]').evaluate_all('ns => ns.map(n => n.dataset.key)')


def test_marks_sit_at_their_time(marks):
    page, _, start = marks
    start()
    assert keys(page) == ['m1','m2','mark:claude:n1','m3','mark:claude:d1','m4','mark:codex:f1']
    n = mark(page, 'claude:n1')
    expect(n).to_have_class('thread-mark')
    expect(n.locator('.thread-mark-title')).to_have_text('示例侧问')
    expect(n.locator('.thread-mark-status')).to_have_text('空闲')
    for key, kind in [('claude:n1','侧问'), ('claude:d1','拖入'), ('codex:f1','分叉')]:
        expect(mark(page,key).locator('.thread-mark-kind')).to_have_text('↳ ' + kind)


def test_live_status_wins(marks):
    page, options, start = marks
    options['rows'][1]['status'] = 'running'
    start()
    n = mark(page, 'claude:n1')
    expect(n.locator('.thread-mark-status')).to_have_text('运行中')
    expect(n.locator('[data-act=handback]')).to_have_count(0)
    expect(n.locator('[data-act=open]')).to_have_count(1)
    for act in ['handback', 'open']:
        expect(mark(page,'claude:d1').locator(f'[data-act={act}]')).to_have_count(1)


def test_handback_from_mark(marks):
    page, options, start = marks
    start()
    n = mark(page,'claude:n1')
    n.hover()
    n.get_by_text('交回结论').click()
    expect(page.locator('#cvText')).to_be_focused()
    expect(page.locator('#referenceChips')).to_contain_text('示例交回结论')
    assert options['posts'] == [{'from':dict(app='claude',id='n1'), 'to':dict(app='codex',id='c1'), 'mode':'smart'}]
    options['fail'] = True
    b = mark(page,'claude:d1').get_by_text('交回结论')
    b.click()
    expect(page.get_by_text('交回没成功：示例错误')).to_be_visible()
    expect(b).to_be_enabled()


def test_open_in_right_pane(marks):
    page, _, start = marks
    start()
    mark(page,'claude:d1').get_by_text('在右栏打开').click()
    assert any(t['kind'] == 'sidechat' and t['convKey'] == 'claude:d1' for t in page.evaluate('consoleAuxUI.getTabs()'))


def test_fetch_rules(marks):
    page, options, start = marks
    start()
    page.wait_for_timeout(500)
    for script in ['void 0','renderMsgs(currentMessages)', "document.dispatchEvent(new CustomEvent('teleply-linked-changed'))"]:
        page.evaluate(script)
        assert len(options['queries']) == 1
    page.evaluate('threadMarks.refresh(cur,true)')
    assert len(options['queries']) == 2
    assert not page.evaluate('threadMarks.polling()')


def test_running_mark_polls(marks):
    page, options, start = marks
    d = options['relations']['children'][1]
    d['status'] = 'running'
    start()
    assert page.evaluate('threadMarks.polling()')
    count = len(options['queries'])
    d['status'] = 'idle'
    page.wait_for_timeout(10500)
    expect(mark(page,'claude:d1').locator('.thread-mark-status')).to_have_text('空闲')
    assert len(options['queries']) > count
    assert not page.evaluate('threadMarks.polling()')


def test_mark_is_not_predecessor(marks):
    page, _, start = marks
    start()
    assert page.evaluate("workspaceUI.capture({...cur},{text:'示例',started:Date.now()}).predecessor") == 'm4'


def test_same_node_after_new_message(marks):
    page, _, start = marks
    start()
    n = mark(page,'claude:n1').element_handle()
    page.evaluate("renderMsgs([...currentMessages,{id:'m5',role:'assistant',text:'示例五',time:'2026-12-14T10:06:00Z'}])")
    assert mark(page,'claude:n1').evaluate('(current, old) => current === old', n)
    assert keys(page)[-3:] == ['m4','mark:codex:f1','m5']


def test_dark_compact(marks):
    page, _, start = marks
    start()
    page.evaluate("TeleplyTheme.set('dark')")
    page.wait_for_timeout(700)
    n = mark(page,'claude:n1')
    actions = n.locator('.thread-mark-actions')
    expect(actions).to_have_css('opacity','0')
    n.hover()
    expect(actions).to_have_css('opacity','1')
    b = n.locator('button').first
    expect(b).to_have_css('background-color','rgba(0, 0, 0, 0)')
    assert b.bounding_box()['height'] <= 24
    expect(n).to_have_css('font-size','12px')


def test_running_mark_keeps_polling(marks):
    # 12-14 merge: the relation list came back unchanged, so the lane's one-shot timer never ran again.
    page, options, start = marks
    d = options['relations']['children'][1]
    d['status'] = 'running'
    start()
    count = len(options['queries'])
    page.wait_for_timeout(10500)
    assert len(options['queries']) > count
    assert page.evaluate('threadMarks.polling()')
    d['status'] = 'idle'
    page.wait_for_timeout(10500)
    expect(mark(page,'claude:d1').locator('.thread-mark-status')).to_have_text('空闲')
    assert not page.evaluate('threadMarks.polling()')


def test_live_status_change_redraws(marks):
    # Only the left column learns that the side chat finished; the relation list still says running.
    page, options, start = marks
    options['relations']['children'][0]['status'] = 'running'
    options['rows'][1]['status'] = 'running'
    start()
    expect(mark(page,'claude:n1').locator('.thread-mark-status')).to_have_text('运行中')
    options['rows'][1]['status'] = 'idle'
    page.evaluate("""() => { for (const c of convItems) { if (c.id === 'n1') c.status = 'idle';
        for (const k of c.children || []) if (k.id === 'n1') k.status = 'idle'; } }""")
    page.wait_for_timeout(10500)
    expect(mark(page,'claude:n1').locator('.thread-mark-status')).to_have_text('空闲')
    assert not page.evaluate('threadMarks.polling()')
