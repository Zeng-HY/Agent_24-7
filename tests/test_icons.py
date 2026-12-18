import os
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

from agents import registry
from motion_check import ORIGIN, handle
from test_web_antigravity import render_page


NAMES = set("""
activity app-window arrow-down arrow-left arrow-up bookmark box check chevron-down chevron-left
chevron-right clipboard-copy clock columns-2 copy download ellipsis external-link file file-code file-text folder folder-input folder-open folder-output folder-plus git-branch grip-vertical image link list-checks list-filter loader-circle menu message-square message-square-plus message-square-quote message-square-text messages-square mic monitor monitor-smartphone
panel-left panel-right panel-right-open pencil pin pin-off plus profile refresh-cw search send settings
sheet signal-high sparkles square square-pen sun-moon ungroup unlink x
""".split())


def test_console_icons(tmp_path):
    manifest = registry.get("antigravity").manifest()
    assert manifest["icon"] == {"kind": "builtin", "key": "antigravity"}
    machine = dict(name="测试", apps=["codex", "antigravity"], voice=False,
                   agents=[registry.get("codex").manifest(), manifest])
    layout = {"groups": [{"id": "sample", "name": "示例分组", "items": ["codex:c2"]}]}
    dest = Path(os.environ.get("ICON_SCREENSHOTS", tmp_path))
    errors, warnings = [], []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        page = browser.new_page(viewport={"width": 1280, "height": 800})
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("console", lambda msg: warnings.append(msg.text) if msg.type == "warning" else None)
        page.route("**/*", lambda route: route.abort())
        page.route(ORIGIN + "/**", handle)
        page.route("**/api/console/layout", lambda route: route.fulfill(json=layout))
        url = ORIGIN + "/?console=1&embedded=1"
        page.route(url, lambda route: route.fulfill(content_type="text/html; charset=utf-8",
                                                   body=render_page(machine)))
        page.goto(url)
        assert errors == []
        default = page.evaluate("Icons.svg('copy')")
        for attr in ('width="16"', 'stroke-width="1.875"', 'stroke-linecap="round"', 'class="tp-ico"'):
            assert attr in default
        assert 'stroke-width="1.5"' in page.evaluate("Icons.svg('copy', {size: 20})")
        em = page.evaluate("Icons.svg('copy', {size: 'em'})")
        assert 'width="1em"' in em and 'stroke-width="2"' in em
        auto = page.evaluate("Icons.svg('copy', {size: null})")
        assert ' width=' not in auto.split(">")[0] and 'stroke-width="1.5"' in auto
        assert page.evaluate("[Icons.svg('nope'), Icons.svg('nope')]") == ["", ""]
        assert warnings.count("没有这个图标：nope") == 1
        assert set(page.evaluate("Icons.names()")) == NAMES
        assert 'class="tp-ico icon"' in page.evaluate("icon('close')")
        assert 'class="mark antigravity"' in page.evaluate("Agents.icon('antigravity')")
        page.locator('.mono-view-tabs button', has_text='分组').click()
        for theme in ("light", "dark"):
            page.evaluate("theme => document.documentElement.dataset.theme = theme", theme)
            for target, menu in ((".console-conv-row", "consoleRowMenu"),
                                 (".console-group-head", "consoleGroupMenu")):
                page.locator(target + ":visible").first.click(button="right")
                buttons = page.locator(f"#{menu} button:visible")
                expect(buttons.first).to_be_visible()
                for button in buttons.all():
                    expect(button.locator(":scope > .tp-ico")).to_have_count(1)
                    assert "+ 新建分组并移入" not in button.inner_text()
                page.screenshot(animations="disabled", path=dest / f"{menu}-{theme}.png")
                page.evaluate("dismissOverlays()")
            page.evaluate("consoleSettings.toggle()")
            expect(page.locator("#settingsSheet")).to_be_visible()
            page.screenshot(animations="disabled", path=dest / f"settings-{theme}.png")
            page.evaluate("dismissOverlays()")
        icons = page.locator("#consoleSidebar svg, #consoleMain .cg-navigation svg, .cv-top svg")
        assert icons.count()
        assert icons.evaluate_all("""nodes => nodes.every(n =>
            n.matches('.tp-ico,.mark,.usage-ring') || n.closest('.console-brand-mark'))""")
        browser.close()
    assert errors == []
