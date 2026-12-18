"""Desktop recovery and progress on the real frontend with an offline catalog."""
import json
import time
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

from test_page_load import Scene, ORIGIN
from test_reading_tools import edge


@pytest.fixture
def session(edge):
    page = edge.new_page(viewport={'width':1280,'height':800}, reduced_motion='no-preference')
    page.set_default_timeout(4500)
    scene = Scene(page)
    scene.reads = []
    scene.active = True
    scene.messages = []
    scene.turn = 't1'
    scene.start = int(time.time()*1000)-25000

    def chat(route):
        q = parse_qs(urlsplit(route.request.url).query)
        scene.reads.append(q)
        tid = q['id'][0]
        history = bool(q.get('around'))
        messages = ([dict(id='old', role='assistant', text='之前的进度', phase='commentary')]
                    if history else scene.messages)
        route.fulfill(json=dict(app='codex',id=tid,title='长对话',folder='测试',messages=messages,
            has_more=False,has_newer=history,activity_current=scene.turn if scene.active else None,
            activity_turns={'t1':dict(started_at=scene.start,status='running' if scene.active else 'completed')},
            status='running' if scene.active else 'idle'))

    page.route('**/api/chat?*',chat)
    page.route('**/api/codex/state?*',lambda r:r.fulfill(json=dict(available=True, running=scene.active,
        settings={},questions=[],active_turn_id=scene.turn if scene.active else None)))
    try:
        yield scene
        assert not scene.errors
    finally:
        page.close()


def old_scene(session):
    scene = dict(mode='chat',conv=dict(app='codex', id='c6',title='长对话'),scroll=41,
                 anchor='old',anchorOffset=-2,saved=100)
    session.page.add_init_script('localStorage.lbr_scene_v1=' + json.dumps(json.dumps(scene)))


def test_desktop_restart_does_not_resume_the_stale_window(session):
    p = session.page
    old_scene(session)
    session.active = False
    session.messages = [dict(id='m'+str(i),role='user',text='模拟消息'+str(i)) for i in range(32)] + [
        dict(id='f',role='assistant',text='新版已经就绪，**安装包**可以下载。',phase='final_answer')]
    session.open(console=True)
    answer=p.locator('#cvMsgs [data-message-id="f"]')
    expect(answer).to_be_in_viewport()
    expect(answer.locator('strong')).to_have_text('安装包')
    assert session.reads and all('around' not in q for q in session.reads)
    assert session.reads[0]['n']==['100']
    assert not p.evaluate('readingUI.historyWindow')
    expect(p.locator('.desk-latest')).to_be_hidden()


def test_explicit_history_can_return_to_the_answer(session):
    p=session.page
    session.active=False
    session.messages=[dict(id='f',role='assistant',text='最新答复',phase='final_answer')]
    session.open(console=True)
    p.evaluate("""openConv({app:'codex',id:'c6',title:'长对话',has_newer:true,
        messages:[{id:'old',role:'assistant',text:'之前的进度'}]})""")
    latest=p.get_by_role('button',name='回到最新',exact=True)
    expect(latest).to_be_visible()
    latest.click()
    expect(p.locator('#cvMsgs')).to_contain_text('最新答复')
    expect(latest).to_be_hidden()
    assert not p.evaluate('readingUI.historyWindow')


def test_phone_keeps_its_anchor(session):
    old_scene(session)
    session.page.set_viewport_size({'width':390,'height':844})
    session.page.goto(ORIGIN+'/')
    session.page.wait_for_function('!!cur')
    assert session.reads[0]['around']==['old']
    assert session.reads[0]['n']==['60']


@pytest.mark.parametrize('reduce',[False,True])
def test_progress_feedback_and_motion(session, reduce):
    p=session.page
    if reduce:p.emulate_media(reduced_motion='reduce')
    session.messages=[dict(id='u',role='user',text='检查排版')]
    session.open(console=True)
    session.enter_chat()
    p.evaluate("""()=>{convItems.find(c=>c.id==='c6').status='running';
      convItems.find(c=>c.id==='c4').status='waiting';renderConvs()}""")
    feedback=p.locator('#deskWorking')
    expect(feedback).to_be_visible()
    expect(feedback).to_contain_text('正在思考')
    expect(p.locator('.activity-heading')).to_have_count(0)
    expect(p.locator('[data-key="codex:c4"] .console-avatar-dot.waiting')).to_have_css('animation-name','none')
    ring=p.locator('#convList [data-key="codex:c6"] .console-avatar-dot')
    expect(ring).to_have_css('animation-name','none' if reduce else 'tp-work-spin')
    if not reduce:
        first=ring.evaluate('n=>getComputedStyle(n).transform')
        p.wait_for_timeout(180)
        assert ring.evaluate('n=>getComputedStyle(n).transform')!=first
    session.messages.extend([
        dict(id='com',role='assistant',text='先检查正文间距。',phase='commentary',activity_turn='t1'),
        dict(id='tool',role='tool',text='读取样式',detail='Get-Content style.css',result='内容',
             activity_title='读取样式',tool_status='running',activity_turn='t1')])
    p.evaluate("loadConv(true)")
    expect(feedback).to_contain_text('正在执行 · 读取样式')
    expect(p.locator('.desk-progress-note')).to_be_visible()
    expect(p.locator('.activity-body')).to_be_hidden()
    p.locator('.activity-heading').click()
    expect(p.locator('.desk-progress-note')).to_be_hidden()
    p.locator('details.activity-item summary').click()
    panel=p.locator('.activity-item .code-wrap').first
    expect(panel.locator('pre')).to_contain_text('Get-Content style.css')
    lines=panel.get_by_role('button',name='保持原始行')
    lines.click()
    expect(panel.get_by_role('button',name='自动换行')).to_have_attribute('aria-pressed','true')
    expect(panel.get_by_role('button',name='复制原文')).to_be_visible()
    p.evaluate("""()=>{currentMessages.push({id:'stream',role:'assistant',phase:'final_answer',
        activity_turn:'t1',streaming:true,text:'答复'});interactionUI.syncWorking()}""")
    expect(feedback).to_contain_text('正在回复')
    p.evaluate("interactionUI.control(cur,{questions:[{status:'pending',turn_id:'t1'}]})")
    expect(feedback).to_be_hidden()
    p.evaluate("interactionUI.control(cur,{questions:[]})")
    expect(feedback).to_be_visible()
    session.active=False
    p.evaluate("loadConv(true)")
    expect(feedback).to_be_hidden()
    p.evaluate("convItems.find(c=>c.id==='c6').status='idle';renderConvs()")
    assert p.evaluate("document.getAnimations().filter(a=>a.animationName==='tp-work-spin').length")==0
