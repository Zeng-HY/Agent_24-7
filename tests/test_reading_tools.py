import io
import os
from pathlib import Path

import pytest
from PIL import Image
from playwright.sync_api import expect, sync_playwright

from motion_check import fake_chat
from test_page_load import Scene


@pytest.fixture(scope="module")
def edge():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        yield browser
        browser.close()


@pytest.fixture
def page(edge):
    context = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    p = context.new_page()
    scene = Scene(p)
    chat = fake_chat("claude", "c1")
    chat["messages"] = [dict(id="answer", role="assistant", text="这段文字可以引用到草稿，也可以带到另一个对话。")]
    p.route("**/api/chat?**", lambda r: r.fulfill(json=chat))
    scene.open(console=True)
    p.evaluate("openConv({app:'claude',id:'c1',title:'示例对话'})")
    expect(p.locator("#cvMsgs p").first).to_be_visible()
    yield p
    context.close()
    assert not scene.errors


def capture(page, state):
    dest = os.environ.get("READING_SCREENSHOTS")
    if dest:
        for theme in ("light", "dark"):
            page.evaluate("theme=>document.documentElement.dataset.theme=theme", theme)
            page.screenshot(path=Path(dest) / f"{state}-{theme}.png")


def select(locator):
    locator.evaluate("""node=>{
      getSelection().selectAllChildren(node);
      node.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));
    }""")


def test_tool_images(page):
    buf = io.BytesIO()
    Image.new("RGB", (160, 90), "#447799").save(buf, format="PNG")
    page.route("**/sample-*.png*", lambda r: r.fulfill(content_type="image/png", body=buf.getvalue()))
    page.evaluate("""()=>{
      const n=el('div');$('cvMsgs').append(n);
      const images=Array.from({length:7},(_,i)=>({name:'示例.png',width:1280,height:720,bytes:46080,
        url:'/sample-'+i+'.png',thumbnail:'/sample-'+i+'.png?thumb=1'}));
      interactionUI.render(n,{id:'images',items:[2,0,7].map((count,i)=>({
        id:'step'+i,role:'tool',text:'读取图片',result:'已读取',tool_status:'completed',
        ...(count?{images:images.slice(0,count)}:{})}))});
    }""")
    page.locator(".activity-heading").click()
    steps = page.locator("details.activity-item")
    steps.first.locator("summary").click()
    sets = page.locator('.desk-pictures')
    expect(sets).to_have_count(2)
    thumbs = sets.first.locator(".desk-picture img")
    expect(thumbs).to_have_count(2)
    expect(thumbs.first).to_have_attribute("src", "/sample-0.png?thumb=1")
    expect(sets.first.locator("summary")).to_have_text("已查看 2 张图像")
    capture(page, "image")
    thumbs.first.click()
    expect(page.locator("#imagePreviewSheet")).to_be_visible()
    expect(page.locator("#fullImage")).to_have_attribute("src", "/sample-0.png")
    assert "iVBORw0" not in page.content()
    expect(steps.nth(1).locator(".tool-images")).to_have_count(0)
    expect(sets.last.locator(".desk-picture")).to_have_count(7)
    expect(sets.last.locator("summary")).to_have_text("已查看 7 张图像")


def test_quote_toolbar(page):
    answer = page.locator("#cvMsgs p").first
    select(answer)
    buttons = page.locator(".console-selection button:visible")
    expect(buttons).to_have_text(["引用", "侧问", "发给…", "复制"])
    capture(page, "quote")
    page.keyboard.press("Control+l")
    expect(page.locator(".reference-chip span")).to_contain_text("“")
    quote, = page.evaluate("referencesUI.snapshot(cur)")
    assert quote["kind"] == "quote" and quote["text"] == answer.inner_text()
    assert (quote["source"]["app"], quote["source"]["id"]) == ("claude", "c1")
    expect(buttons).to_have_count(0)
    capture(page, "quoted")


@pytest.mark.parametrize("attrs,key", [("data-app='claude' data-id='s1'", "s1"), ("", "x1"), ("", None)])
def test_side_source(page, attrs, key):
    page.evaluate("""([attrs,key])=>{
      const tile=el('div','cw-tile');
      if(key)tile.dataset.chat='codex:x1';
      tile.style.cssText='position:fixed;top:100px;left:100px;width:500px;z-index:5';
      tile.innerHTML='<div class="cside-msgs" style="height:250px" '+attrs+'><p>侧边文字</p></div>';
      document.body.append(tile);
    }""", [attrs, key])
    select(page.locator(".cw-tile p").last)
    expect(page.locator("#consoleSelCopyBtn")).to_be_visible()
    if key:
        page.locator("#consoleSelQuoteBtn").click()
        source = page.evaluate("referencesUI.snapshot(cur)[0].source")
        assert (source["app"], source["id"]) == ("claude" if attrs else "codex", key)
    else:
        expect(page.locator("#consoleSelQuoteBtn")).to_be_hidden()
        expect(page.locator("#consoleSelSendBtn")).to_be_hidden()


def test_quote_limits(page):
    def add(text, source=True):
        return page.evaluate("([text,ok])=>referencesUI.addQuote(cur,{text,source:ok?cur:null})", [text, source])
    assert not add(" ") and not add("文字", False)
    assert add("甲") and not add("甲")
    expect(page.get_by_text("已经引用过这一段", exact=True).last).to_be_visible()
    assert add("长" * 2001) and add("乙")
    expect(page.locator(".reference-chip").nth(1)).to_contain_text("只带首尾")
    assert not add("丙")
    expect(page.get_by_text("一条消息最多带 3 段引文", exact=True).last).to_be_visible()


def test_send_to(page):
    target = dict(kind="chat", app="codex", id="x1", title="目标草稿")
    page.route("**/api/composer/references?**", lambda r: r.fulfill(json={"items": [target]}))
    page.evaluate("window.openConv=t=>window.chosen=t")
    for cancel in (True, False):
        select(page.locator("#cvMsgs p").first)
        expect(page.locator("#consoleSelSendBtn")).to_be_visible()
        page.keyboard.press("Control+Shift+l")
        row = page.locator("#referenceResults button")
        expect(row).to_be_visible()
        if cancel:
            page.locator("#referencePicker .sh-head button").click()
            assert not page.evaluate("window.chosen")
            assert not page.evaluate("t=>referencesUI.snapshot(t)", target)
        else:
            row.click()
            assert page.evaluate("window.chosen") == target
            quote, = page.evaluate("t=>referencesUI.snapshot(t)", target)
            assert quote["source"]["id"] == "c1" and quote["text"]


def test_plan(page):
    page.evaluate("""()=>{
      const n=el('div');n.id='samplePlan';$('cvMsgs').append(n);
      window.planItems=['completed','in_progress','pending','skipped','failed'].map((status,i)=>(
        {status,text:['整理资料','校对说明','生成报告','可选附录','读取示例'][i]}));
      renderPlan(n,{items:planItems});window.savedRow=n.children[2];
    }""")
    rows = page.locator("#samplePlan .plan-row")
    assert rows.evaluate_all("rows=>rows.map(r=>r.classList[1])") == ["done","doing","todo","skipped","failed"]
    expect(page.locator("#samplePlan .plan-head")).to_have_text("进度 1 / 5 · 失败 1 · 跳过 1")
    capture(page, "plan")
    assert page.evaluate("""()=>{planItems[1].status='completed';renderPlan(samplePlan,{items:planItems});
      return savedRow.isSameNode(samplePlan.children[2]) && savedRow.classList.contains('done')}""")
