"""Cross-assistant browsing with synthetic conversations and intercepted HTTP."""
import re
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect, sync_playwright

from test_web_agents import ORIGIN, NOW, render_page, serve_static
from agents import legacy, registry


@pytest.mark.parametrize('engine',['webkit','chrome'])
def test_delegation_controls_and_navigation(engine):
    apps=['codex','claude','deepseek']
    machine={'name':'Fixture','apps':apps,'agents':registry.manifests_for(apps),
             'voice':False,**legacy.page_capabilities(apps)}
    def row(app,tid,**kw):
        return dict(app=app,id=tid,title=tid,status='idle',updated=NOW,**kw)
    readable=row('codex','readable',kind='subagent',readable=True,parent='worker')
    extra=row('codex','extra',kind='subagent',readable=True,parent='worker')
    worker=row('codex','worker',kind='delegated',readable=True,children=[readable],child_count=2)
    root=row('claude','root',children=[worker],child_count=1)
    native=row('deepseek','native',kind='subagent',parent='owner')
    owner=row('deepseek','owner',children=[native],child_count=1)
    state={'infer':False,'linked':True}
    lists=[]
    def router(route):
        req=route.request
        u=urlsplit(req.url)
        q=parse_qs(u.query)
        if u.path=='/':
            return route.fulfill(content_type='text/html; charset=utf-8',body=render_page(machine))
        if serve_static(route,u.path):
            return
        data={}
        if u.path=='/api/chats':
            grouped=q.get('group_delegated')==['1']
            lists.append(grouped)
            flat=row('codex','worker',children=[readable],child_count=1)
            if q['app']==['codex']:
                data={'items':[flat|{'delegated_from':{'title':'root'}}]}
            else:
                items=[root,owner] if grouped and state['linked'] else [row('claude','root'),flat,owner]
                data={'items':items,'total':len(items)}
        elif u.path=='/api/settings/delegation':
            if req.method=='POST':
                state['infer']=req.post_data_json['delegation_infer']
            data={'delegation_infer':state['infer']}
        elif u.path=='/api/chats/children':
            assert q['group_delegated']==['1'] and q['id']==['worker'] and q['offset']==['1']
            data={'items':[extra],'total':2}
        elif u.path=='/api/chats/unlink':
            assert req.method=='POST' and req.post_data_json=={'app':'codex','id':'worker'}
            state['linked']=False
            data={'ok':True}
        elif u.path=='/api/chat':
            data=row(q['app'][0],q['id'][0],messages=[],runtime={})
        route.fulfill(json=data)

    with sync_playwright() as pw:
        browser=pw.webkit.launch() if engine=='webkit' else pw.chromium.launch(channel='chrome')
        try:
            page=browser.new_page(reduced_motion='reduce')
            page.route('**/*',router)
            page.goto(ORIGIN)
            def item(key):
                return page.locator('#convList [data-key="'+key+'"]')
            expect(item('codex:worker')).to_be_visible()
            assert lists and not any(lists)
            page.evaluate("openSheet('navSheet')")
            page.locator('#settingsBtn').click()
            local=page.get_by_label('将跨助手指挥的对话折叠到主对话下')
            infer=page.get_by_label('自动从记录识别第三方调度器')
            expect(local).not_to_be_checked()
            expect(infer).to_be_enabled()
            infer.check()
            expect(infer).to_be_enabled()
            assert state['infer']
            local.check()
            page.evaluate('dismissOverlays()')
            item('fold:claude:root').click()
            expect(item('codex:worker').locator('.badge-sm')).to_have_text('Codex')
            expect(item('codex:worker')).to_contain_text('跨助手任务')
            item('fold:codex:worker').click()
            item('more:codex:worker').click()
            expect(item('codex:extra')).to_be_visible()
            pad='e=>parseFloat(getComputedStyle(e).paddingLeft)'
            assert item('codex:readable').evaluate(pad)-item('codex:worker').evaluate(pad)==12
            item('codex:readable').click()
            page.wait_for_function("cur?.id==='readable'")
            page.evaluate('closeConv(true)')
            item('fold:deepseek:owner').click()
            item('deepseek:native').click()
            page.wait_for_function("cur?.id==='owner'")
            page.evaluate('closeConv(true)')
            page.locator('.conversation-home .chip[data-app=codex]').click()
            expect(item('codex:worker')).to_contain_text('由「root」指挥')
            page.locator('.conversation-home .chip[data-app=all]').click()
            item('codex:worker').get_by_label('移出到顶层').click()
            expect(item('codex:worker')).not_to_have_class(re.compile('conv-child'))
            assert not state['linked'] and page.evaluate('cur===null')
            page.reload()
            expect(item('codex:worker')).to_be_visible()
            page.evaluate("openSheet('navSheet')")
            page.locator('#settingsBtn').click()
            expect(local).to_be_checked()
            expect(infer).to_be_checked()
            infer.uncheck()
            expect(infer).to_be_enabled()
            with page.expect_request(lambda req: urlsplit(req.url).path=='/api/chats' and 'group_delegated' not in req.url):
                local.uncheck()
            page.wait_for_function("localStorage.getItem('lbr_group_delegated')==='0'")
            assert not state['infer']
        finally:
            browser.close()
