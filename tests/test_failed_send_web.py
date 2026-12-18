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


def start(scene, chat="c6", console=True, state="rejected", age_ms=60000, **extra):
    item = dict(position_version=2, predecessor=f"{chat}-a12", rid="r-fail", app="codex", id=chat,
                started=int(time.time()*1000)-age_ms, state=state, note="示例原因",
                text="示例一", originalText="示例一", transport="agent",
                body=dict(draft_id="d_fail", intent="auto"), draft_id="d_fail",
                attempts=2, images=[], references=[], **extra)
    page = scene.page
    page.add_init_script("localStorage.lbr_outbox_v1=" + json.dumps(json.dumps([item])))
    scene.open(console=console)
    scene.enter_chat()
    return page.locator(".bub.user.outbox.problem")


def test_bubble_shows_reason_and_buttons(scene):
    bubble = start(scene)
    expect(bubble.locator(".outbox-reason")).to_have_text("没发出去：示例原因")
    expect(bubble.locator(".outbox-attempts")).to_have_text(re.compile(r"已试 2 次 · [0-9]{2}:[0-9]{2}"))
    expect(bubble.get_by_role("button")).to_have_text(["重发", "恢复草稿", "移除"])
    expect(bubble.locator(".outbox-state")).to_have_count(0)


def test_remove_and_undo(scene):
    bubble = start(scene)
    bar = scene.page.locator("#consoleUndoBar")
    for key in (False, True):
        bubble.get_by_text("移除").click()
        expect(bubble).to_have_count(0)
        expect(bar).to_be_visible()
        expect(bar).to_contain_text("已移除")
        expect(scene.page.locator("#toast.show")).to_have_count(0)
        if key:
            scene.page.keyboard.press("Control+z")
        else:
            bar.get_by_role("button", name="撤销").click()
        expect(bubble).to_be_visible()


def test_restore_into_empty_input(scene):
    bubble = start(scene)
    bubble.get_by_text("恢复草稿").click()
    expect(scene.page.locator("#cvText")).to_have_value("示例一")
    expect(bubble).to_have_count(0)
    expect(scene.page.locator("#consoleUndoBar")).to_be_hidden()


def test_restore_when_same_draft_is_in_input(scene):
    bubble = start(scene)
    field = scene.page.locator("#cvText")
    scene.page.evaluate("workspaceUI.setDraftId('d_fail')")
    field.fill("示例一")
    bubble.get_by_text("恢复草稿").click()
    expect(bubble).to_have_count(0)
    expect(field).to_have_value("示例一")
    expect(field).to_be_focused()


def test_replace_needs_second_click(scene):
    bubble = start(scene)
    field = scene.page.locator("#cvText")
    field.fill("别的话")
    bubble.get_by_text("替换草稿…").click()
    expect(field).to_have_value("别的话")
    bubble.get_by_text("再点一次替换").click()
    expect(field).to_have_value("示例一")
    expect(bubble).to_have_count(0)


def test_arrow_up_and_bubble_keys(scene):
    bubble = start(scene)
    field = scene.page.locator("#cvText")
    field.fill("abc")
    field.press("End")
    field.press("ArrowUp")
    expect(field).to_be_focused()
    field.fill("")
    field.press("ArrowUp")
    expect(bubble).to_be_focused()
    bubble.press("Escape")
    expect(field).to_be_focused()
    field.press("ArrowUp")
    bubble.press("Delete")
    expect(bubble).to_have_count(0)
    expect(scene.page.locator("#consoleUndoBar")).to_be_visible()


def test_enter_on_bubble_resends(scene):
    bubble = start(scene)
    scene.page.locator("#cvText").press("ArrowUp")
    expect(bubble).to_be_focused()
    with scene.page.expect_response("**/api/agents/codex/send") as response:
        scene.page.keyboard.press("Enter")
    assert response.value.request.method == "POST"
    assert response.value.request.post_data_json["draft_id"] == "d_fail"
    assert len(scene.times("/api/agents/codex/send")) == 1


def test_waiting_row_for_failures(scene):
    start(scene, chat="c4")
    scene.page.locator('[aria-controls=monoWaitingPanel]').click()
    waiting = scene.page.locator(".mono-waiting")
    expect(waiting.locator(".mono-waiting-head")).to_have_text("等我处理 · 1")
    waiting.locator(".mono-waiting-failed .mono-waiting-row").click()
    bubble = scene.page.locator('[data-outbox-rid="r-fail"]')
    expect(bubble).to_be_focused()
    assert scene.page.evaluate("cur.id") == "c4"
    bubble.get_by_text("移除").click()
    expect(waiting).to_be_hidden()


@pytest.mark.parametrize("state, extra, label, unsure", [
    ("queued", {"delivered_as": "queued"}, "已排队 ›", False),
    ("unconfirmed", {}, "没确认送达 · 核对 ›", True),
])
def test_long_waits_keep_their_label(scene, state, extra, label, unsure):
    # Both are past the 30-minute mark; only a send with no answer at all gets the gray question mark.
    bubble = start(scene, state=state, age_ms=40 * 60 * 1000, **extra)
    expect(bubble.locator(".outbox-state")).to_have_text(label)
    assert ("unsure" in bubble.get_attribute("class").split()) is unsure
    expect(bubble.get_by_role("button", name="重发")).to_have_count(0)


def test_phone_unchanged(scene):
    bubble = start(scene, console=False)
    expect(bubble.locator(".outbox-state")).to_have_text("未提交 ›")
    expect(bubble.locator(".message-actions")).to_be_hidden()
