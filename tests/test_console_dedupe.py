import os

import pytest
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

from motion_check import ORIGIN, handle
from test_web_antigravity import render_page


def test_shared_styles_and_stop_entry():
    static = Path(__file__).resolve().parents[1] / "static"
    for name in ("sidebar-ui.js", "interaction.css"):
        source = (static / name).read_text("utf8")
        assert "infinite" not in source
        assert "blur(" not in source
    assert "停止当前轮" not in (static / "console-input.js").read_text("utf8")


@pytest.fixture
def console_page():
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        page = browser.new_page(viewport={"width": 1280, "height": 800})
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.route("**/*", lambda route: route.abort())
        page.route(ORIGIN + "/**", handle)
        url = ORIGIN + "/?console=1&embedded=1"
        page.route(url, lambda route: route.fulfill(content_type="text/html; charset=utf-8",
                   body=render_page(dict(name="测试", apps=["claude", "codex"], voice=False))))
        page.goto(url)
        page.locator("#convList .conv").first.click()
        yield page
        assert errors == []
        browser.close()


def test_topbar_child_count(console_page):
    # 挂靠、侧边对话、文件，加上 console-mono-shell.js 追加的分屏；新建对话的「+」不在里面（12-14 U1c）
    tools = console_page.locator("#convView .cv-console-tools > *")
    expect(tools).to_have_count(4)
    expect(console_page.locator('#convView .cv-console-tools [aria-label="在当前目录新建对话"]')).to_have_count(0)


def test_console_dedupe_in_edge(console_page, tmp_path):
    page = console_page
    dest = Path(os.environ.get("DEDUPE_SCREENSHOTS", tmp_path))
    top = page.locator("#convView .cv-top")
    expect(page.locator('[aria-label="在当前目录新建对话"]')).to_have_count(0)
    for theme in ("light", "dark"):
        page.evaluate("theme => document.documentElement.dataset.theme = theme", theme)
        top.screenshot(path=dest / f"top-{theme}.png")
    top.get_by_role("button", name="对话菜单").click()
    expect(page.locator("#convMenu")).to_be_visible()
    expect(page.locator("#convMenu")).not_to_contain_text("停止当前轮")
    page.evaluate("dismissOverlays()")
    page.evaluate("window.openNewSheet = payload => window.sameDir = payload")
    page.keyboard.press("Alt+n")
    assert page.evaluate("window.sameDir.app") in ("claude", "codex")
    page.locator("#consoleViewMoreBtn").click()
    page.locator("#monoViewMenu").get_by_role("button", name="按文件夹看").click()
    project = page.locator(".tree-proj").filter(has_text="示例项目").first
    expect(project.locator(".tree-add")).to_have_css("display", "none")
    page.evaluate("window.newChatUI.open = payload => window.projectNew = payload")
    project.click(button="right")
    action = page.locator("#consoleRowMenu").get_by_role("button", name="在这里新建对话")
    expect(action).to_be_visible()
    page.screenshot(path=dest / "project-menu.png")
    action.click()
    assert page.evaluate("window.projectNew") == {
        "app": "codex", "folder": "D:/Projects/示例项目", "name": "示例项目", "projectless": False,
    }
    project.focus()
    page.keyboard.press("Shift+F10")
    expect(action).to_be_visible()
    page.evaluate("dismissOverlays()")
    page.wait_for_timeout(1000)
    assert page.evaluate("document.getAnimations().length") == 0
