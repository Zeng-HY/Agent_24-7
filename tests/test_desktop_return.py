"""Switch between main conversations without losing a draft or moving the list."""
import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def page(edge):
    page = edge.new_page(reduced_motion='reduce')
    scene = Scene(page)
    page.set_default_timeout(5000)
    scene.open(console=True)
    try:
        yield page
        assert not scene.errors
    finally:
        page.close()


def open_row(page, i):
    page.locator(f'#convList .conv[data-key="codex:c{i}"]').first.click()
    page.wait_for_function(f"cur?.id==='c{i}' && document.querySelector('#cvMsgs').dataset.ready")


def test_switch_restore_and_branch(page):
    f = page.locator('#cvText')
    open_row(page, 6)
    f.fill('this is a draft')
    y = page.locator('#cvMsgs').evaluate("box => (box.scrollTop=103, box.scrollTop)")
    assert y > 0
    open_row(page, 8)
    f.fill('another draft')
    page.keyboard.press('Alt+ArrowLeft')
    expect(f).to_have_value('this is a draft')
    page.wait_for_function("document.querySelector('#cvMsgs').dataset.ready && Math.abs(document.querySelector('#cvMsgs').scrollTop-103)<3")
    expect(page.locator('.desk-arrows button').first).to_be_disabled()
    page.locator('.desk-arrows button').last.click()
    expect(f).to_have_value('another draft')
    page.keyboard.press('Alt+ArrowLeft')
    open_row(page, 4)
    expect(page.locator('.desk-arrows button').last).to_be_disabled()
    assert page.evaluate("deskMemory.recent().map(c=>c.id)")[:3] == ['c4','c6','c8']


def test_restore_is_not_an_explicit_visit(page):
    page.evaluate("""() => openConv({app:'codex',id:'c6',title:'测试对话 6'},false,{restore:true})""")
    assert page.evaluate("deskMemory.recent()") == []
    open_row(page, 8)
    page.keyboard.press('Alt+ArrowLeft')
    assert page.evaluate("cur.id") == 'c6'
    assert page.evaluate("deskMemory.recent().map(c=>c.id)") == ['c6','c8']
    page.keyboard.press('Alt+ArrowRight')
    assert page.evaluate("cur.id") == 'c8'


def test_return_to_paged_out_message(page):
    from urllib.parse import parse_qs, urlsplit
    requests = []

    def serve(route):
        q = parse_qs(urlsplit(route.request.url).query)
        tid = q['id'][0]
        around = q.get('around', [''])[0]
        requests.append((tid, around))
        earlier = tid == 'c6' and (len(requests) == 1 or bool(around))
        rows = [dict(id=f'm{i}', role='assistant', text='段落 ' + str(i) + '。' * 22)
                for i in range(0 if earlier else 110, 60 if earlier else 170)]
        route.fulfill(json=dict(app='codex', id=tid, title='多页记录', status='idle', messages=rows,
                                has_more=not earlier, has_newer=earlier, next_cursor=None))

    page.route('**/api/chat?*', serve)
    open_row(page, 6)
    page.locator('#cvMsgs').evaluate("box => {box.scrollTop = 412}")
    saved = page.evaluate("""() => {
      const box = document.querySelector('#cvMsgs'), y = box.getBoundingClientRect().top;
      return [...box.children].find(n => n.getBoundingClientRect().bottom > y).dataset.messageId;
    }""")
    open_row(page, 8)
    page.keyboard.press('Alt+ArrowLeft')
    page.wait_for_function("readingUI.historyWindow && document.querySelector('#cvMsgs').dataset.ready")
    assert ('c6', saved) in requests
    assert abs(page.locator('#cvMsgs').evaluate("box=>box.scrollTop") - 412) <= 2


def test_inbox_does_not_move_the_active_row(page):
    open_row(page, 6)
    row = page.locator('#convList .conv[data-key="codex:c6"]')
    before = row.bounding_box()['y']
    page.evaluate("""() => {
        convItems.find(c=>c.id==='c4').status='waiting';
        renderConvs();
    }""")
    expect(page.locator('.mono-pending-count')).to_have_text('1')
    assert row.bounding_box()['y'] == before
    page.locator('[aria-controls=monoWaitingPanel]').click()
    assert row.bounding_box()['y'] == before
