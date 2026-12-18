"""Offline Edge coverage for desktop-only conversation memory."""
import pytest
from playwright.sync_api import sync_playwright

from test_page_load import Scene


@pytest.fixture(scope="module")
def browser():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge")
        yield browser
        browser.close()


@pytest.fixture
def scene(browser):
    context = browser.new_context(reduced_motion="reduce")
    scene = Scene(context.new_page())
    try:
        yield scene
        assert scene.errors == []
    finally:
        context.close()


def test_editor_and_settings(scene):
    scene.open(console=True)
    page = scene.page
    conv = {"app": "codex", "id": "shared", "title": "编号 01 · notes.md", "folder": "docs"}
    page.evaluate("c => window.sample = c", conv)
    page.evaluate("""() => {
      const render = window.renderConvs;
      window.renderCount = 0;
      window.renderConvs = () => { window.renderCount++; render(); };
      deskMemory.edit(sample);
    }""")
    dialog = page.get_by_role("dialog", name="修改本地短标题")
    field = dialog.get_by_role("textbox", name="本地短标题")
    assert field.evaluate("n => n === document.activeElement")
    field.fill(" 草稿 ")
    page.keyboard.press("Escape")
    assert page.evaluate("deskMemory.aliases()") == []
    page.evaluate("deskMemory.edit(sample)")
    field.fill(" <本地> ")
    field.press("Enter")
    assert page.evaluate("renderCount") >= 1
    assert page.evaluate("deskMemory.title(sample)") == "<本地>"
    assert page.evaluate("deskMemory.alias({...sample, app:'claude'})") == ""
    page.evaluate("deskMemory.setEnabled(false)")
    scene.open(console=True)
    page.evaluate("c => window.sample = c", conv)
    assert page.evaluate("deskMemory.enabled()") is False
    assert page.evaluate("deskMemory.title(sample)") == conv["title"]
    assert page.evaluate("deskMemory.aliases()") == [{**conv, "alias": "<本地>"}]
    page.evaluate("deskMemory.setEnabled(true); deskMemory.edit(sample)")
    dialog.get_by_role("button", name="清除").click()
    field.press("Enter")
    assert page.evaluate("deskMemory.aliases()") == []
    assert page.evaluate("deskMemory.title(sample)") == conv["title"]
    assert not any("rename" in url.path for url, _ in scene.requests)


def test_shorten_and_disambiguate(scene):
    scene.open(console=True)
    result = scene.page.evaluate("""() => {
      const title = '我们继续做  核对双语校对结果，涉及表格 QA-17.xlsx，接下来逐条检查后把变更说明整理好交给审阅人，';
      const a = {app:'codex', id:'a', title:title + '中文引言'};
      const b = {...a, id:'b', title:title + '英文引言'};
      deskMemory.visit(a);
      deskMemory.visit(b);
      return [deskMemory.title(a), deskMemory.title(b),
        deskMemory.title({title:'请帮我看看 QA-17.xlsx'}),
        deskMemory.title({title:'参考文献合集，' + '长篇文献目录'.repeat(10)})];
    }""")
    assert result[:2] == [f"核对双语校对结果 · 涉及表格 QA-17.xlsx · {part}" for part in ("中文引言", "英文引言")]
    assert result[2] == "请帮我看看 QA-17.xlsx"
    assert result[3] == "参考文献合集，" + "长篇文献目录" * 10


@pytest.mark.parametrize("denied", [False, True])
def test_recent_metadata_and_limit(scene, denied):
    if denied:
        scene.page.add_init_script("""for (const op of ['getItem','setItem']) {
          const original = Storage.prototype[op];
          Storage.prototype[op] = function(key,...args) {
            if (key.startsWith('lbr_desk_memory')) throw new Error('unavailable');
            return original.call(this,key,...args);
          };
        }""")
    scene.open(console=True)
    page = scene.page
    assert page.evaluate("deskMemory.recent()") == []
    page.evaluate("""() => {
      for (let i=0; i<=200; i++) deskMemory.visit({app:'codex',id:String(i),title:'样例'});
      const c = {app:'codex', id:'7', title:'原题', folder:'数据', body:'PRIVATE_BODY'};
      deskMemory.visit({...c,app:'claude'});
      deskMemory.visit(c);
      deskMemory.visit({...c,id:''});
      deskMemory.recent()[0].title = 'mutated';
    }""")
    if not denied:
        scene.open(console=True)
        assert not page.evaluate("JSON.stringify(localStorage).includes('PRIVATE_BODY')")
    rows = page.evaluate("deskMemory.recent()")
    assert len(rows) == len({(r["app"], r["id"]) for r in rows}) == 200
    assert rows[0] == {"app": "codex", "id": "7", "title": "原题", "folder": "数据", "openedAt": rows[0]["openedAt"]}
    assert rows[1]["app"] == "claude"
    assert rows[0]["openedAt"] > 10**12
    assert rows == sorted(rows, key=lambda r: r["openedAt"], reverse=True)


def test_identical_long_instructions(scene):
    scene.open(console=True)
    titles = scene.page.evaluate("""() => {
      const a = {app:'codex', id:'a', folder:'开发',
        title:'请帮我核对操作指南，逐条核实操作步骤并保留目前的编号与格式，完成以后再整理一份变更清单交给我'};
      const b = {...a, id:'b', folder:'发布'};
      deskMemory.visit(a);
      deskMemory.visit(b);
      return [deskMemory.title(a), deskMemory.title(b)];
    }""")
    assert titles == ["核对操作指南 · 开发", "核对操作指南 · 发布"]
