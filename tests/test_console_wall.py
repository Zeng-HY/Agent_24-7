"""Desktop split monitoring, preview typography, and long Codex runs."""
import json
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

from playwright.sync_api import sync_playwright, expect

from agents import registry
import chats
import codex_apptools
import chat_history
from test_web_antigravity import ORIGIN, render_page, serve_static


def test_rollout_recovers_turn_and_tracks_public_commands(tmp_path):
    path = tmp_path / "rollout.jsonl"
    def event(kind, **data):
        with path.open('a', encoding='utf8') as f:
            f.write(json.dumps({'timestamp':'2026-12-12T14:00:00Z','type':kind,'payload':data})+'\n')
    event('event_msg',type='task_started',turn_id='current')
    event('response_item',type='custom_tool_call',name='exec',input="tools.exec_command({cmd:'rg secret_value test.py'})",call_id='id-1')
    entry = chat_history.Transcript(path, 'codex').refresh()
    assert entry.messages[-1]['tool_status']=='running'
    event('response_item',type='custom_tool_call_output',call_id='id-1',output='x' * (2<<20))
    event('response_item', type='message',role='assistant',phase='commentary',content=[])
    assert codex_apptools.latest_turn_state(path)['turn_id']=='current'
    entry.refresh()
    assert entry.messages[-1]['tool_status']=='completed'
    assert 'test.py' in entry.messages[-1]['text']
    assert 'secret_value' not in json.dumps(entry.messages)
    event('event_msg',type='task_complete',turn_id='current')
    assert not codex_apptools.latest_turn_state(path)['running']


def test_sidebar_title_index(tmp_path, monkeypatch):
    monkeypatch.setattr(chats,'CODEX_HOME',tmp_path)
    p=tmp_path/'session_index.jsonl'
    p.write_text('{"id":"abc","thread_name":"original"}\n',encoding='utf8')
    assert chats._codex_titles()['abc']=='original'
    with p.open('a',encoding='utf8') as f:
        f.write('invalid\n{"id":"abc","thread_name":"renamed"}\n')
    assert chats._codex_titles()['abc']=='renamed'


def test_workspace_in_edge():
    apps=['codex','claude','deepseek','antigravity']
    machine=dict(name="测试",apps=apps,agents=registry.manifests_for(apps),voice=False)
    conversations=[dict(app=apps[i%4],id=str(i),title='对话 '+str(i+1),cwd='D:/work',folder='work',
                        status='idle',updated=1796890000000-i) for i in range(7)]
    full='~~~text\nFirst '+('very long English text. '*350)+'Last word\n~~~'
    def message(text,short=False):
        return dict(id='reply',role='assistant',text=text,length=len(full),truncated=short)
    errors, sends, pictures=[],[],[]
    def route(r):
        u=urlsplit(r.request.url)
        path=u.path
        if path=='/':
            return r.fulfill(content_type='text/html; charset=utf-8',body=render_page(machine))
        if serve_static(r,path):return
        if path=='/api/chats':return r.fulfill(json={'items': conversations,'total':len(conversations)})
        if path=='/api/chat':
            n=int(parse_qs(u.query)['id'][0])
            return r.fulfill(json={**conversations[n], 'messages':[message(full[:6000],True)]})
        if path=='/api/chat/message':return r.fulfill(json=message(full))
        if path.endswith('/state'):
            return r.fulfill(json=dict(available=True, running=False, settings={'model':'test','reasoningEffort':'high'}))
        if path=='/api/claude/catalog':
            return r.fulfill(json=dict(model=[dict(name='Opus', selected=True)],effort=[dict(name='High',selected=True)]))
        if path=='/api/deepseek/models':
            model=dict(id='test',name='DeepSeek',reasoning=dict(efforts=[dict(id='low',name='Low'),dict(id='high',name='High')]))
            return r.fulfill(json=dict(groups=[dict(id='ds',models=[model])]))
        if path=='/api/agents/antigravity/choices':
            model=dict(id='neon',label='Gemini Neon',efforts=[dict(id='high',label='High')])
            return r.fulfill(json=dict(model=dict(detected='neon',detected_effort='high',options=[model])))
        if path.endswith('/send'):sends.append(path)
        if path.endswith('/preview-local'):
            html=r.request.post_data_json['href'].endswith('.html')
            return r.fulfill(json=dict(name='read.html' if html else 'read.md',kind='text',
                path='D:/work/docs/read.'+('html' if html else 'md'),text=(
                '<h1>Preview</h1><p>Source Serif Sample</p><img src="figure.png">' if html else
                '# Preview\n\nSource Serif Sample\n\n![图](figure.png)\n\n'+full)))
        if path.endswith('/preview-binary'):
            pictures.append(r.request.post_data_json)
            return r.fulfill(content_type='image/png',body=Path('static/apple-touch-icon.png').read_bytes())
        return r.fulfill(json={'ok':True,'items':[]})

    with sync_playwright() as pw:
        browser=pw.chromium.launch(channel='msedge',headless=True)
        p=browser.new_page(viewport={'width':1540,'height':900})
        p.set_default_timeout(6500)
        p.on('pageerror',lambda e:errors.append(str(e)))
        p.route('**/*',route)
        p.goto(ORIGIN+'/?console=1&embedded=1')
        p.locator('#convList .conv').first.click()
        pre=p.locator('#cvMsgs .prose-fence pre')
        expect(pre).to_contain_text('Last word')
        assert pre.evaluate('el=>el.scrollWidth<=el.clientWidth+1 && el.clientHeight>=el.scrollHeight-1')
        p.evaluate("consoleAuxUI.openPreview({target:{...cur},href:'D:/work/docs/read.md'})")
        p.wait_for_function("document.querySelector('.cprev-markdown img')?.naturalWidth>0")
        assert pictures[0]['cwd']=='D:/work/docs'
        p.evaluate("document.fonts.ready")
        session=p.context.new_cdp_session(p)
        session.send('DOM.enable')
        session.send('CSS.enable')
        for selector in ['.cprev-markdown p','#cvMsgs .prose-fence code']:
            node=session.send('DOM.querySelector',dict(nodeId=session.send('DOM.getDocument')['root']['nodeId'],selector=selector))
            fonts=session.send('CSS.getPlatformFontsForNode',node)['fonts']
            assert any(font['familyName'] in ('Segoe UI', 'Segoe UI Variable Text', 'Microsoft YaHei UI') and font['glyphCount'] > 0 for font in fonts),fonts
        p.evaluate("consoleAuxUI.openPreview({target:{...cur},href:'D:/work/docs/read.html'})")
        frame=p.frame_locator('.cprev-frame')
        expect(frame.locator('p')).to_have_text('Source Serif Sample')
        assert frame.locator('p').evaluate('async e=>{await document.fonts.ready;return ![...document.fonts].some(f=>f.family.includes("Source Serif")) && getComputedStyle(document.body).fontFamily.startsWith(\'"Segoe UI Variable Text"\')}')
        assert frame.locator('img').evaluate("async img=>{await img.decode();return img.naturalWidth>0}")
        p.evaluate('consoleAuxUI.closeAll()')
        p.evaluate("renderRuntime({model:'demo',context_state:'available',percent:67,used_tokens:670,context_window:1000})")
        # 12-14 Q4: the console hides #ctxRing; the meter at the composer's bottom-right opens the same sheet.
        p.locator('#usageMeter').click()
        p.locator('#usageMeterPop').get_by_role('button', name='会话状态').click()
        expect(p.locator('#runtimeSheet .runtime-meter')).to_have_text('67%')
        p.keyboard.press('Escape')
        p.evaluate("codexUI.previewImage({url:'/apple-touch-icon.png',name:'image.png'})")
        expect(p.locator('#fullImage')).to_be_visible()
        p.wait_for_timeout(350)
        r=p.locator('#fullImage').bounding_box()
        assert abs(r['y'] + r['height']/2 - 450) < 15, r
        p.keyboard.press('Escape')
        def drag(n):
            src=p.locator('#convList .conv').nth(n).bounding_box()
            p.mouse.move(src['x']+50,src['y']+src['height']/2)
            p.mouse.down()
            p.mouse.move(1480,830,steps=10)
        for n in range(1,6):
            drag(n)
            expect(p.locator('.cw-outline')).to_have_count(n+1)
            p.mouse.up()
            expect(p.locator('.cw-tile')).to_have_count(n+1)
            sizes=[x.bounding_box() for x in p.locator('.cw-tile').all()]
            if n==2:assert sizes[2]['width']>1.9*sizes[0]['width']
            if n==4:assert sizes[4]['height']>1.9*sizes[0]['height']
        for provider, labels in [('claude:1',['Opus','High']),('deepseek:2',['DeepSeek','High']),
                                 ('antigravity:3',['Gemini Neon','High'])]:
            tile=p.locator('.cw-tile[data-chat="'+provider+'"]')
            expect(tile.locator('.cside-picker-val')).to_have_text(labels)
            expect(tile.locator('textarea')).to_have_attribute('placeholder','输入消息…')
        drag(6)
        p.mouse.up()
        expect(p.locator('.cw-tile')).to_have_count(6)
        p.keyboard.press('Control+2')
        p.keyboard.type('draft')
        p.locator('.cw-tile').nth(1).locator('.cw-name').dblclick()
        expect(p.locator('.cw-tile:visible')).to_have_count(1)
        p.keyboard.press('Escape')
        expect(p.locator('.cw-tile:visible')).to_have_count(6)
        expect(p.locator('.cw-tile').nth(1).locator('textarea')).to_have_value('draft')
        p.locator('.cw-main .cw-btn').first.click()
        expect(p.locator('#cvText')).to_be_visible()
        assert p.evaluate("""() => {
            const box=document.createElement('div');
            const items=Array.from({length:4},(_,i)=>({id:String(i),source_id:'exec:'+i,
                role:'tool',activity_title:'检查桌面窗口',text:'检查桌面窗口',
                tool_status:i===3?'running':'completed'}));
            interactionUI.render(box,{id:'check',items,last:true});
            const head=box.querySelector('.activity-heading');
            if(head.getAttribute('aria-expanded')!=='true')head.click();
            return [...box.querySelectorAll('.activity-title')].map(el=>el.textContent);
        }""")==['检查桌面窗口 × 3','检查桌面窗口']
        # The compact picker and drag-and-drop must drive the same wall.
        p.locator(".mono-split").click()
        picker=p.locator("#monoSplitPicker input")
        picker.fill("对话 3")
        picker.press("ArrowDown")
        expect(p.locator("#monoSplitPicker button:focus")).to_have_text("对话 3")
        p.keyboard.press("Enter")
        expect(p.locator(".cw-tile")).to_have_count(2)
        expect(p.locator(".cw-tile").last.locator(".cw-name")).to_have_text("对话 3")
        p.locator('.cw-main .cw-btn').first.click()
        expect(p.locator(".cw-tile")).to_have_count(0)
        assert not errors, errors
        assert not sends
        browser.close()


def test_second_tile_images_and_isolated_drafts():
    apps = ['antigravity', 'codex']
    machine = dict(name='Test', apps=apps, agents=registry.manifests_for(apps), voice=False)
    items = [dict(app='antigravity' if i==0 else 'codex', id=str(i), title=f'分屏 {i+1}',
                  cwd='D:/work', folder='work', status='running' if i==1 else 'idle',
                  updated=1796890000000-i) for i in range(6)]
    uploads, sends, errors = [], [], []

    def route(r):
        u = urlsplit(r.request.url)
        q = parse_qs(u.query)
        if u.path=='/':
            return r.fulfill(content_type='text/html; charset=utf-8', body=render_page(machine))
        if serve_static(r, u.path):
            return
        if u.path=='/api/chats':
            return r.fulfill(json={'items':items, 'total':len(items)})
        if u.path=='/api/chat':
            return r.fulfill(json={**items[int(q['id'][0])], 'messages':[]})
        if u.path.endswith('/state'):
            running=q.get('id')==['1']
            return r.fulfill(json=dict(available=True, running=running, status='running' if running else 'idle',
                                       active_turn_id='live' if running else None,
                                       settings=dict(model='astra',effort='low' if running else None),
                                       catalog=dict(models=[
                                           dict(id='astra',name='GPT-6.3-Astra',efforts=['low','high','xhigh']),
                                           dict(id='other',name='Other model',efforts=['medium','high'],default_effort='medium'),
                                       ]),capabilities_now=dict(attachments=True,stop=True,settings=['model','effort'],
                                                                send_modes=['send','steer','queue'])))
        if u.path=='/api/files/upload':
            assert q['id']==['2'] and q['app']==['codex']
            return r.fulfill(json=dict(kind='file',upload='doc2',name='note.md',path='D:/note.md'))
        if u.path.endswith('/upload'):
            uploads.append(q)
            return r.fulfill(json={'id':'img-'+str(len(uploads))})
        if u.path.endswith('/send'):
            sends.append((u.path,r.request.post_data_json))
            return r.fulfill(json={'accepted':True})
        return r.fulfill(json={'ok':True,'items':[]})

    with sync_playwright() as pw:
        br = pw.chromium.launch(channel='msedge',headless=True)
        try:
            p=br.new_page(viewport={'width':1320,'height':810},device_scale_factor=1.25,reduced_motion='reduce')
            p.set_default_timeout(5000)
            p.on('pageerror',lambda e:errors.append(str(e)))
            p.route('**/*',route)
            p.goto(ORIGIN+'/?console=1&embedded=1')
            p.locator('#convList .conv[data-key="antigravity:0"]').first.click()
            p.locator('#cvText').fill('主对话草稿')
            p.evaluate('c=>consoleWall.add(c)',items[1])
            second=p.locator('.cw-tile[data-chat="codex:1"]')
            p.locator('#cvText').click()
            expect(second.locator('.cside-add')).to_be_visible()
            expect(second.locator('.cside-stop')).to_be_visible()
            expect(second.locator('textarea')).to_have_attribute('placeholder','输入消息…')
            expect(second.locator('.cside-picker-val')).to_have_text(['GPT-6.3-Astra','低'])
            main=p.locator('#convView .cv-row').bounding_box()
            other=second.locator('.cside-composer').bounding_box()
            assert abs(main['width']-other['width'])<=1 and abs(main['height']-other['height'])<=1, (main,other)
            with p.expect_file_chooser() as event:
                second.locator('.cside-add').click()
            event.value.set_files('static/tray-online.png')
            expect(second.locator('.cside-photo')).to_have_count(1)
            expect(second.locator('.cside-send')).to_have_text('插话')
            second.locator('.cside-thumb').click()
            expect(p.locator('#fullImage')).to_be_visible()
            p.keyboard.press('Escape')
            second.locator('.cside-remove').click()
            expect(second.locator('.cside-stop')).to_be_visible()
            def image(tile, event):
                tile.locator('textarea').evaluate("""(el,kind)=>{
                  const d=new DataTransfer();
                  d.items.add(new File(['test'],'screen.png',{type:'image/png'}));
                  el.dispatchEvent(kind==='paste'?new ClipboardEvent(kind,{clipboardData:d,bubbles:true,cancelable:true}):
                       new DragEvent(kind,{dataTransfer:d,bubbles:true,cancelable:true}));
                }""",event)
                expect(tile.locator('.cside-photo')).to_have_count(1)
            image(second,'paste')
            p.evaluate('items=>items.forEach(c=>consoleWall.add(c))',items[2:])
            expect(p.locator('.cw-tile .cside-add:visible')).to_have_count(5)
            expect(p.locator('.cw-tile .cside-composer-foot:visible')).to_have_count(5)
            assert p.locator('.cw-tile .cside-composer').evaluate_all(
                'nodes=>nodes.every(n=>n.scrollWidth<=n.clientWidth+1)')
            third=p.locator('.cw-tile[data-chat="codex:2"]')
            expect(p.locator('.cw-tile .cside-picker-btn:visible')).to_have_count(10)
            expect(third.locator('.cside-picker-val')).to_have_text(['GPT-6.3-Astra','默认'])
            assert all(v=='输入消息…' for v in p.locator('.cw-tile .cside textarea').evaluate_all(
                'nodes=>nodes.map(n=>n.placeholder)'))
            assert p.locator('.cw-tile .cside-composer').evaluate_all(
                'nodes=>nodes.every(n=>n.scrollWidth<=n.clientWidth+1)')
            image(third,'drop')
            third.locator('.cw-head button').last.click()
            p.locator('#consoleUndoBar button').click()
            expect(third.locator('.cside-photo')).to_have_count(1)
            second.locator('textarea').fill('看这张图')
            with p.expect_response('**/api/agents/codex/send'):
                second.locator('.cside-send').click()
            assert uploads[0]['id']==['1'] and uploads[0]['app']==['codex']
            sent=sends[0][1]
            assert sent['id']=='1' and sent['text']=='看这张图' and sent['attachments']==['img-1']
            assert sent['intent']=='steer' and sent['expected_turn']=='live'
            expect(second.locator('.cside-photo')).to_have_count(0)
            expect(third.locator('.cside-photo')).to_have_count(1)
            assert 'settings' not in sent
            third.locator('.cside-picker-btn').first.click()
            third.get_by_role('option',name='Other model').click()
            expect(third.locator('.cside-picker-val')).to_have_text(['Other model','中'])
            third.locator('.cside-picker-btn').last.click()
            menu=third.locator('.cside-pop:visible').bounding_box()
            rect=third.bounding_box()
            assert rect['y']<=menu['y'] and menu['x']+menu['width']<=rect['x']+rect['width']
            third.get_by_role('option',name='高',exact=True).click()
            expect(third.locator('.cside-picker-val')).to_have_text(['Other model','高'])
            third.locator('input[type=file]').set_input_files(
                dict(name='note.md',mimeType='text/markdown',buffer=b'## Test'))
            expect(third.locator('.cside-document')).to_contain_text('note.md')
            third.locator('.cw-head button').last.click()
            p.locator('#consoleUndoBar button').click()
            expect(third.locator('.cside-picker-val')).to_have_text(['Other model','高'])
            expect(third.locator('.cside-document')).to_contain_text('note.md')
            expect(second.locator('.cside-picker-val')).to_have_text(['GPT-6.3-Astra','低'])
            third.locator('textarea').focus()
            expect(third.locator('.cside-send')).to_have_text('发送')
            with p.expect_response('**/api/agents/codex/send'):
                third.locator('textarea').press('Enter')
            assert uploads[1]['id']==['2'] and len(sends)==2
            assert sends[1][1]['id']=='2' and sends[1][1]['attachments']==['img-2']
            assert sends[1][1]['references'][0]['upload']=='doc2'
            assert sends[1][1]['settings']==dict(model='other',effort='high')
            assert sends[1][1]['expected_settings']==dict(model='astra',effort=None)
            expect(p.locator('#cvText')).to_have_value('主对话草稿')
            assert not errors,errors
        finally:
            br.close()
