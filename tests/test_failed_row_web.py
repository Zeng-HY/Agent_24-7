import json
import re
import time

import pytest
from playwright.sync_api import expect

from test_page_load import Scene
from test_reading_tools import edge


@pytest.fixture
def scene(edge):
    page = edge.new_page(reduced_motion="reduce")
    scene = Scene(page)
    try:
        yield scene
        assert scene.errors == []
    finally:
        page.close()


def seed(scene, items):
    now = int(time.time()*1000)
    records = []
    for index, fields in enumerate(items):
        chat = fields.get("id", "c4")
        rid = fields.get("rid", f"r-{index}")
        record = dict(position_version=2, predecessor=f"{chat}-a12", rid=rid, app="codex", id=chat,
                      started=now-index, state="rejected", note="示例原因", text="示例一",
                      transport="agent", body=dict(draft_id=rid, intent="auto"), draft_id=rid,
                      attempts=2, images=[], references=[])
        record.update(fields)
        record.setdefault("originalText", record["text"])
        records.append(record)
    scene.page.add_init_script("localStorage.lbr_outbox_v1=" + json.dumps(json.dumps(records)))
    scene.open(console=True)
    scene.enter_chat()
    if items:
        scene.page.locator('[aria-controls=monoWaitingPanel]').click()
    return scene.page.locator(".mono-waiting-failed")


def test_row_names_chat_and_text(scene):
    rows = seed(scene, [{}])
    expect(rows).to_have_count(1)
    expect(rows.locator(".mono-waiting-title")).to_have_text("示例一")
    expect(rows.locator(".mono-waiting-conv")).to_have_text("没发出去 · 测试对话 4")
    expect(rows.locator(".mono-waiting-row")).to_have_attribute("title", "测试对话 4：示例一")
    expect(scene.page.locator(".mono-waiting-head")).to_have_text("等我处理 · 1")


def test_title_from_record(scene):
    rows = seed(scene, [dict(id="c99", title="示例标题")])
    expect(rows.locator(".mono-waiting-conv")).to_have_text("没发出去 · 示例标题")


def test_unknown_chat(scene):
    rows = seed(scene, [dict(id="c99")])
    expect(rows.locator(".mono-waiting-conv")).to_have_text("没发出去 · 找不到原对话")
    scene.page.route("**/api/chat?*id=c99*", lambda route: route.fulfill(status=404, json={"error":"示例错误"}))
    rows.locator(".mono-waiting-row").click()
    expect(scene.page.locator("#toast")).to_contain_text("打不开原对话。这条可以点 × 清掉")


def test_dismiss_and_undo(scene):
    rows = seed(scene, [{}])
    rows.locator(".mono-waiting-dismiss").click()
    expect(rows).to_have_count(0)
    expect(scene.page.locator(".mono-waiting")).to_be_hidden()
    bar = scene.page.locator("#consoleUndoBar")
    expect(bar).to_be_visible()
    expect(bar).to_contain_text("已移除")
    bar.get_by_role("button", name="撤销").click()
    expect(rows).to_have_count(1)


def test_delete_key(scene):
    rows = seed(scene, [dict(rid="r-a"), dict(rid="r-b")])
    first = scene.page.locator('[data-rid="r-a"] .mono-waiting-row')
    second = scene.page.locator('[data-rid="r-b"] .mono-waiting-row')
    first.focus()
    first.press("Delete")
    expect(first).to_have_count(0)
    expect(second).to_be_focused()
    scene.page.keyboard.press("Delete")
    expect(rows).to_have_count(0)
    expect(scene.page.locator("#cvText")).to_be_focused()


def test_four_failures(scene):
    rows = seed(scene, [{} for _ in range(4)])
    expect(rows).to_have_count(3)
    more = scene.page.locator(".mono-waiting-more")
    expect(more).to_have_text("还有 1 条没发出去")
    more.click()
    expect(rows).to_have_count(4)
    expect(more).to_have_count(0)


def test_old_day_shows_date(scene):
    rows = seed(scene, [dict(started=int((time.time()-2*86400)*1000))])
    expect(rows.locator(".mono-waiting-when")).to_have_text(re.compile(r"^\d{1,2}月\d{1,2}日$"))


def test_long_text_and_empty(scene):
    message = "示例文"*10
    rows = seed(scene, [dict(text=message), dict(text="")])
    expect(rows.locator(".mono-waiting-title")).to_have_text(
        [message[:16]+"…", "（只有图片或附件）"])


def test_text_gets_first_line(scene):
    message = "示例文"*10
    rows = seed(scene, [dict(text=message)])
    expect(rows.locator(".mono-waiting-title")).to_have_text(message[:16]+"…")
    expect(rows.locator(".mono-waiting-title")).to_be_visible()
    got = scene.page.evaluate("""() => {
        const el = document.querySelector(".mono-waiting-failed .mono-waiting-title");
        const a = el.getBoundingClientRect(), b = el.parentElement.querySelector('.mono-waiting-conv').getBoundingClientRect();
        return {width: Math.round(a.width), below: b.top >= a.bottom - 1};
    }""")
    assert got["below"] and got["width"] >= 120


def test_capture_saves_title(scene):
    seed(scene, [])
    scene.page.evaluate("workspaceUI.capture({...cur},{text:'示例',started:Date.now()})")
    records = scene.page.evaluate("JSON.parse(localStorage.lbr_outbox_v1)")
    assert records[0]["title"] == "测试对话 6"


def test_dark(scene):
    rows = seed(scene, [{}])
    scene.page.evaluate("TeleplyTheme.set('dark')")
    scene.page.wait_for_timeout(700)
    expect(rows.locator(".mono-waiting-dismiss")).to_have_css("background-color", "rgba(0, 0, 0, 0)")
