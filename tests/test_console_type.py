"""Desktop console typography and idle rendering."""
import re
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

from motion_check import ORIGIN, handle
from test_web_antigravity import render_page


def test_console_styles():
    static = Path(__file__).resolve().parents[1] / 'static'
    files = ['console', 'console-preview', 'console-sidechat', 'console-glass',
             'console-composer', 'console-file-menu', 'console-wall', 'console-mono',
             'console-mono-shell', 'console-mono-thread', 'console-mono-composer',
             'console-mono-menus', 'console-settings', 'usage-meter']
    corner = r'(?:0|inherit|50%|var\(--tp-r-(?:xs|sm|md|lg|full)\))'
    for name in files:
        css = (static / (name + '.css')).read_text('utf8')
        if name == 'console-mono-thread':  # Active rings are the sole continuous desktop animation.
            css = css.replace('animation:tp-work-spin .9s linear infinite', '', 1)
        assert not re.search(r'Source Serif|infinite|blur\(', css, re.I), name
        for value in re.findall(r'border-radius:\s*([^;}]+)', css):
            assert re.fullmatch(corner + r'(?:\s+' + corner + r'){0,3}\s*(?:!important)?', value.strip()), (name, value)
        if name == 'console-mono-menus':
            css = re.sub(r'(\.menu-row > span\[data-icon="box"\]::before\s*\{[^}]*font:600 )10px', r'\g<1>12px', css)
        for prop, value in re.findall(r'(?<![-\w])(font(?:-weight|-size)?):\s*([^;}]+)', css):
            if prop != 'font-size':
                assert not re.match(r'(500|650|700|bold)\b', value), (name, value)
            if prop != 'font-weight':
                size = re.match(r'(?:(?:400|600)\s+)?([\d.]+)px', value)
                assert not size or float(size[1]) >= 12, (name, value)


def test_console_type_in_edge():
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel='msedge', headless=True)
        page = browser.new_page(viewport={'width': 1280, 'height': 800}, color_scheme='light')
        page.on('pageerror', lambda error: errors.append(str(error)))
        page.route('**/*', lambda route: route.abort())
        page.route(ORIGIN + '/**', handle)
        url = ORIGIN + '/?console=1&embedded=1'
        page.route(url, lambda route: route.fulfill(content_type='text/html; charset=utf-8',
                   body=render_page(dict(name='测试', apps=['claude', 'codex'], voice=False))))
        page.goto(url)
        page.locator('#convList .conv').first.click()
        paragraph = page.locator('#cvMsgs .reply-text p').first
        expect(paragraph).to_have_css('font-size', '15px')
        expect(paragraph).to_have_css('line-height', '25px')
        page.wait_for_timeout(1000)
        assert page.evaluate('document.getAnimations().length') == 0
        buttons = page.locator('#convView .cv-top :is(.cv-sidechat-btn,#cvPreviewProjectDir,.mono-split)')
        assert buttons.count()
        for button in buttons.all():
            expect(button).to_have_css('font-weight', '400')
            expect(button).to_have_css('height', '28px')
        page.locator('#consoleViewMoreBtn').click()
        page.locator("#monoViewMenu button:has-text('新建分组…')").click()
        dots = page.locator('.console-color-btn')
        assert dots.count()
        for button in dots.all():
            dot = button.bounding_box()
            assert dot['width'] == dot['height'] == 26
        save = page.locator('#consoleGroupSaveBtn')
        assert save.evaluate("""btn => {
            const probe = document.createElement('span');
            probe.style.color = 'var(--mono-pri)';
            btn.append(probe);
            const expected = getComputedStyle(probe).color;
            probe.remove();
            return getComputedStyle(btn).backgroundColor === expected;
        }""")
        browser.close()
    assert errors == []
