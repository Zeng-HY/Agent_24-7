"""Edge, fake services: motion must not gate selection or retype final answers."""
import re

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def page(edge):
    p = edge.new_page(reduced_motion='no-preference')
    p.set_default_timeout(4500)
    scene = Scene(p)
    scene.open(console=True)
    scene.enter_chat()
    p.wait_for_function("document.querySelector('#cvMsgs').dataset.ready")
    p.evaluate("clearTimeout(convTimer); readingUI.pauseStream()")
    try:
        yield p
        assert not scene.errors
    finally:
        p.close()


@pytest.mark.parametrize('mode', ['full','lite','system'])
def test_no_deferred_complete_answers(page, mode):
    if mode=='system':
        page.emulate_media(reduced_motion='reduce')
    if mode=='lite':
        page.evaluate("document.documentElement.dataset.glassQuality='lite'")
    text = '这是已完整收到的答复。'*48
    actual = page.evaluate("""text=>{
      const row={id:'last',role:'assistant',text,phase:'final_answer'};
      renderMsgs([...currentMessages,row]);
      return document.querySelector('[data-message-id=last] .reply-text').textContent;
    }""",text)
    assert actual.strip()==text
    page.evaluate("""()=>{
       renderMsgs([...currentMessages,{id:'chunk',role:'assistant',text:'分块'.repeat(100),streaming:true}]);
    }""")
    if mode!='full':
        assert page.locator('[data-message-id=chunk] .reply-text').text_content().strip()=='分块'*100
    assert page.evaluate("""()=>{
       const last={...currentMessages.at(-1),streaming:false,phase:'final_answer',text:'分块'.repeat(160)+'完毕'};
       renderMsgs([...currentMessages.slice(0,-1),last]);
       return document.querySelector('[data-message-id=chunk] .reply-text').textContent.trim().endsWith('完毕');
    }""")


def test_key_open_and_interrupt(page):
    btn=page.locator('#consoleViewMoreBtn')
    btn.focus()
    btn.press('Enter')
    menu=page.locator('#monoViewMenu')
    expect(menu).to_have_class(re.compile('desk-key-open'))
    assert menu.evaluate("m=>m.getAnimations({subtree:true}).length")==0
    page.keyboard.press('Escape')
    page.evaluate("""()=>{const b=document.querySelector('#consoleViewMoreBtn');b.click();closeSheet('monoViewMenu')}""")
    page.wait_for_timeout(190)
    expect(menu).to_be_hidden()
    assert not menu.evaluate("m=>m.classList.contains('is-open')")
    btn.click()
    expect(menu).to_be_visible()
    assert menu.locator('.box').evaluate("m=>getComputedStyle(m).animationName")=='tp-desk-menu'
    assert menu.locator('.box button').first.evaluate("m=>getComputedStyle(m).animationName")=='none'
    page.keyboard.press('Escape')


def test_only_adjacent_hints_in_the_same_strip_skip_the_delay(page):
    page.locator('#cvOpenSideChat').hover()
    hint=page.locator('#deskHint')
    expect(hint).to_be_visible()
    page.locator('#cvPreviewProjectDir').hover()
    assert hint.is_visible() and '预览项目文件' in hint.inner_text()
    page.locator('#consoleViewMoreBtn').hover()
    assert not hint.is_visible()
    expect(hint).to_be_visible()
    page.keyboard.press('Escape')
    expect(hint).to_be_hidden()
