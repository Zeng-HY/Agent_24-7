import base64
import io
import json
from urllib.parse import urlsplit
from unittest.mock import Mock

from PIL import Image
import pytest
from playwright.sync_api import expect

from agents import registry
import activity_records
import chat_history
from test_page_load import Scene
from test_reading_tools import edge


def image_block(size):
    stream=io.BytesIO()
    Image.new("RGB", size, "#236ccb").save(stream,format="PNG")
    return {"type":"input_image","image_url":"data:image/png;base64,"+base64.b64encode(stream.getvalue()).decode()}


@pytest.fixture()
def entry(tmp_path):
    path=tmp_path/'record.jsonl'
    def write(kind,**kw):
        with path.open('a',encoding='utf8') as f:
            f.write(json.dumps(dict(type=kind,timestamp='2026-12-18T02:12:03Z',payload=kw))+'\n')
    write('event_msg',type='task_started',turn_id='t1')
    for i,pics in enumerate([[(600,400),(190,400)],[(600,400)]]):
        write('response_item',type='custom_tool_call',name='exec',call_id='pic'+str(i),input='tools.view_image({path:"private"})')
        output=[{'type':'input_text','text':'private'},*[image_block(size) for size in pics],
                {'type':'input_image','image_url':'https://invalid.example/ignore'}]
        write('response_item',type='custom_tool_call_output',call_id='pic'+str(i),output=output)
    return chat_history.Transcript(path,'codex',tid='c6').refresh()


def test_image_metadata_and_local_guard(entry):
    rows=[activity_records.public_message(m) for m in entry.messages]
    assert [m['tool_image_count'] for m in rows]==[2,1]
    assert not any(x in json.dumps(rows) for x in ['data:image','private','_picture_span','invalid.example'])
    agent=registry.get('codex')
    h=Mock()
    h.server.history.transcript.return_value=None,entry
    h._console_local_only.return_value=False
    params=dict(id='c6',message=rows[0]['id'],index=1,thumb=True)
    agent.http_post(h,'tool-image',params)
    assert not h.server.history.transcript.called and not h._send.called
    h._console_local_only.return_value=True
    agent.http_post(h,'tool-image',params)
    assert h._send.call_args.args[2]=='image/webp'
    for bad in [dict(index=-1),dict(message='no-such-row'),dict(index=2),dict(index='1')]:
        h.reset_mock()
        agent.http_post(h,'tool-image',params|bad)
        assert not h._send.called and h._json.call_args.args[1] in (400,404)


@pytest.fixture
def scene(edge):
    page=edge.new_page(reduced_motion="reduce")
    page.set_default_timeout(4200)
    fixture=Scene(page)
    fixture.mutations=[]
    def layout(route):
        if route.request.method=='POST':
            fixture.mutations.append(route.request.post_data_json)
        route.fulfill(json=fixture.layout)
    fixture.layout=dict(groups=[],pinned=[],docked={})
    page.route('**/api/console/layout',layout)
    yield fixture
    page.close()
    assert not fixture.errors


def keyrow(page,n):
    k=('codex' if n%2==0 else 'claude')+':c'+str(n)
    return page.locator('#convList .conv[data-key="'+k+'"]')


def drag(page,source,target):
    def center(loc):
        rect=loc.bounding_box()
        return rect['x']+rect['width']/2,rect['y']+rect['height']/2
    page.mouse.move(*center(source))
    page.mouse.down()
    page.mouse.move(*center(target),steps=9)
    page.mouse.up()
    page.wait_for_timeout(220)


def order(page):
    return page.locator('#convList .conv').evaluate_all('rows=>rows.map(r=>r.dataset.key)')


def test_drag_order_survives_reload_and_keyboard(scene):
    scene.open(console=True)
    p=scene.page
    ids=order(p)
    drag(p,keyrow(p,4),keyrow(p,1))
    assert order(p)[:4]==[ids[3],*ids[:3]]
    assert not scene.mutations
    p.evaluate("convItems.reverse();renderConvs()")
    assert order(p)[:4]==[ids[3],*ids[:3]]
    p.reload()
    expect(keyrow(p,4)).to_be_visible()
    assert order(p)[:4]==[ids[3],*ids[:3]]
    keyrow(p,4).press('Alt+ArrowDown')
    assert order(p)[:4]==[ids[0],ids[3],ids[1],ids[2]]
    p.locator('#consoleViewMoreBtn').click()
    p.get_by_text('恢复自动排序',exact=True).click()
    assert order(p)==ids


def hide(p,n):
    keyrow(p,n).click(button='right')
    p.get_by_text('从列表移除',exact=True).click()
    expect(keyrow(p,n)).to_have_count(0)


def test_remove_only_hides_even_for_active_chat(scene):
    scene.open(console=True)
    scene.enter_chat()
    p=scene.page
    seen_writes=[]
    p.on('request',lambda r: seen_writes.append(urlsplit(r.url).path) if r.method=='POST' else None)
    p.locator('#cvText').fill('未发送草稿')
    hide(p,6)
    expect(p.locator('#cvText')).to_have_value('未发送草稿')
    assert p.evaluate('cur.id')=='c6'
    p.locator('#consoleUndoBar button').click()
    expect(keyrow(p,6)).to_be_visible()
    hide(p,6)
    p.reload()
    expect(keyrow(p,2)).to_be_visible()
    expect(keyrow(p,6)).to_have_count(0)
    p.keyboard.press('Control+k')
    p.locator('.desk-find input').fill('测试对话 6')
    expect(p.locator('.desk-find-row').first).to_contain_text('已从列表移除')
    p.keyboard.press('Escape')
    p.locator('#consoleViewMoreBtn').click()
    p.get_by_text('已移除的对话 · 1',exact=True).click()
    p.locator('.desk-removed-item button').click()
    expect(keyrow(p,6)).to_be_visible()
    assert not scene.mutations
    assert not any(url.startswith('/api/') and url.endswith(('/archive','/delete','/unlink')) for url in seen_writes)


def test_hidden_parent_keeps_child_and_original_links(scene):
    scene.layout.update(pinned=['codex:c2'],docked={'codex:c4':'codex:c2'})
    scene.open(console=True)
    p=scene.page
    p.evaluate("deskViews.select('groups')")
    hide(p,2)
    expect(keyrow(p,4)).to_be_visible()
    assert p.evaluate('consoleUI.getLayout().docked')==scene.layout['docked']
    assert p.evaluate('consoleUI.getLayout().pinned')==['codex:c2']
    assert not any(x.get('action')!='sync_meta' for x in scene.mutations)
    p.keyboard.press('Control+,')
    p.locator('#desk-tab-chat').click()
    p.locator('#deskRestoreList').click()
    p.locator('.desk-removed-item button').click()
    p.keyboard.press('Escape')
    expect(keyrow(p,2)).to_have_attribute('data-zone','pinned')


def test_consecutive_image_tools_keep_aspect_and_order(scene,entry):
    import tool_images
    p=scene.page
    seen=[]
    def serve(route):
        params=route.request.post_data_json
        raw,content=tool_images._record_image(entry,params['message'],params['index'],params['thumb'])
        seen.append(params)
        route.fulfill(content_type=content,body=raw)
    p.route('**/api/agents/codex/tool-image',serve)
    rows=[activity_records.public_message(m) for m in entry.messages]
    p.route('**/api/chat?*',lambda r:r.fulfill(json=dict(app='codex',id='c6',title='读图',messages=rows,status='idle')))
    scene.open(console=True)
    scene.enter_chat()
    head=p.locator('#cvMsgs .activity-heading')
    expect(head).to_be_visible()
    assert seen==[]
    head.click()
    photos=p.locator('.desk-picture img')
    expect(photos).to_have_count(3)
    p.wait_for_function("Array.from(document.querySelectorAll('.desk-picture img')).every(i=>i.naturalWidth)")
    dims=photos.evaluate_all("items=>items.map(i=>[i.width,i.height])")
    assert dims==[[120,80],[38,80],[120,80]]
    assert len(seen)==3 and all(x['thumb'] for x in seen)
    summary=p.locator('.desk-pictures summary')
    expect(summary).to_have_text('已查看 3 张图像')
    summary.click()
    expect(photos.first).to_be_hidden()
    summary.click()
    photos.nth(1).click()
    p.wait_for_function("document.getElementById('fullImage').naturalHeight===400")
    assert len(seen)==4 and seen[-1]['index']==1 and not seen[-1]['thumb']
    assert 'data:image/png;base64' not in p.locator('.desk-pictures').inner_html()

def test_filtered_moves_leave_other_apps_in_place(scene):
    scene.open(console=True)
    page=scene.page
    drag(page,keyrow(page,4),keyrow(page,1))
    before=order(page)
    page.evaluate("convApp='codex';renderConvs()")
    drag(page,keyrow(page,6),keyrow(page,4))
    page.evaluate("convApp='all';renderConvs()")
    after=order(page)
    assert after[0]=='codex:c6'
    assert all(a==b for a,b in zip(before,after) if a.startswith('claude:'))
    assert not scene.mutations


def test_restore_after_filter_and_manual_order(scene):
    scene.open(console=True)
    p=scene.page
    drag(p,keyrow(p,5),keyrow(p,2))
    original=order(p)
    hide(p,5)
    p.evaluate("convItems.reverse();renderConvs()")
    assert 'claude:c5' not in order(p)
    p.locator('#consoleUndoBar button').click()
    assert order(p)==original


def test_files_view_orders_inside_one_folder(scene):
    scene.open(console=True)
    p=scene.page
    p.evaluate("deskViews.select('projects')")
    folder=p.locator('#consoleSidebar .tree-group[data-key="p:codex|p-lq"]')
    folder.locator('.tree-proj').click()
    rows=folder.locator('.tree-item')
    expect(rows.first).to_be_visible()
    before=rows.evaluate_all("nodes=>nodes.map(n=>n.dataset.id)")
    drag(p,rows.nth(2),rows.first)
    assert rows.first.get_attribute('data-id')==before[2]
    assert not scene.mutations
    p.reload()
    expect(rows.first).to_have_attribute('data-id',before[2])


def test_interleaved_picture_groups_remember_user_fold(scene,entry):
    p=scene.page
    rows=[activity_records.public_message(m) for m in entry.messages]
    rows.insert(1,dict(id='mid',role='assistant',phase='commentary',activity_turn='t1',text='下一步'))
    p.route('**/api/agents/codex/tool-image',lambda r:r.fulfill(status=404,json={}))
    p.route('**/api/chat?*',lambda r:r.fulfill(json=dict(app='codex',id='c6',title='读图',messages=rows,status='idle')))
    scene.open(console=True)
    scene.enter_chat()
    p.locator('#cvMsgs .activity-heading').click()
    expect(p.locator('.desk-pictures summary')).to_have_text(['已查看 2 张图像','已查看 1 张图像'])
    expect(p.locator('.desk-picture.unavailable')).to_have_count(3)
    p.locator('.desk-pictures summary').first.click()
    expect(p.locator('.desk-pictures[open]')).to_have_count(1)
    p.locator('.activity-heading').click()
    p.locator('.activity-heading').click()
    expect(p.locator('.desk-pictures[open]')).to_have_count(1)
