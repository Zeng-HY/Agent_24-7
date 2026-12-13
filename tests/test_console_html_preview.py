"""Desktop HTML preview: keep report assets readable without granting scripts access."""
import base64
import io
from PIL import Image
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright

import console_layout
from agents import registry
from test_web_antigravity import ORIGIN, render_page, serve_static


def test_html_report_with_embedded_and_local_images(tmp_path):
    png = Path("static/apple-touch-icon.png").read_bytes()
    (tmp_path / "images").mkdir()
    (tmp_path / "images" / "a b.png").write_bytes(png)
    (tmp_path / "layout.css").write_text(".header {color:rgb(11, 22, 33);background-image:url('images/a%20b.png')}")
    report = tmp_path / "design.html"
    markup = """
      <!doctype html><link rel="stylesheet" href="layout.css">
      <style>input:not(:checked) ~ picture .second {display:none}</style>
      <h1 class="header">Design</h1>
      <input id="detail" type="checkbox"><label for="detail">Show</label>
      <img data-src="images/a%20b.png?v=1" onload="parent.postMessage('bad','*')">
      <picture><source srcset="images/a%20b.png 1x"><img class="second"></picture>
      <svg width="32" height="24" viewBox="0 0 32 24"><rect width="32" height="24" fill="red"/></svg>
      <img id="dynamic"><script>window.alert("not allowed");const photos=["IMAGE_DATA"]</script>
      <iframe src="https://invalid.example/frame"></iframe>
      <img src="https://invalid.example/picture.png" alt="Remote">
      <script src="https://invalid.example/a.js"></script>
    """
    # A second real PNG stored only inside script data, beyond the usual text limit.
    buf = io.BytesIO()
    Image.new("RGB", (37, 15), "red").save(buf, format="PNG")
    data = "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode("ascii")
    report.write_text(markup.replace("IMAGE_DATA", data)
                      .replace("const photos=", "/*" + "x"*(2<<20) + "*/const photos="), encoding="utf8")
    apps = ["codex"]
    machine = dict(name="preview", apps=apps, agents=registry.manifests_for(apps), voice=False)
    chat = dict(app="codex", id="1", title="Preview", cwd=str(tmp_path), folder="doc", status="idle", updated=1)
    guard = dict(client_ip="127.0.0.1", headers={})
    external, errors = [], []

    def route(r):
        url = urlsplit(r.request.url)
        path = url.path
        if url.hostname != urlsplit(ORIGIN).hostname:
            external.append(r.request.url)
            return r.abort()
        if path == "/":
            return r.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if serve_static(r,path):
            return
        if path == "/api/chats":
            return r.fulfill(json=dict(items=[chat], total=1))
        if path == "/api/chat":
            return r.fulfill(json={**chat, "messages":[]})
        if path.endswith("/preview-local"):
            return r.fulfill(json=console_layout.preview_local_target(r.request.post_data_json, **guard))
        if path.endswith("/preview-binary"):
            asset, mime = console_layout.resolve_preview_binary(r.request.post_data_json, **guard)
            return r.fulfill(path=str(asset), content_type=mime)
        return r.fulfill(json={"ok":True, "items":[]})

    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="msedge", headless=True)
        p = browser.new_page(viewport={"width":1440,"height":880})
        p.set_default_timeout(8000)
        p.on("pageerror", lambda e: errors.append(str(e)))
        p.route("**/*", route)
        p.goto(ORIGIN+"/?console=1&embedded=1")
        p.locator("#convList .conv").first.click()
        p.evaluate("href=>consoleAuxUI.openPreview({target:{...cur},href})", str(report))
        frame = p.frame_locator(".cprev-frame")
        expect(frame.locator("h1")).to_have_text("Design")
        expect(p.locator(".cprev-frame")).to_have_attribute("sandbox", "")
        expect(frame.locator("iframe,script,[onload]")).to_have_count(0)
        expect(frame.locator("h1")).to_have_css("color", "rgb(11, 22, 33)")
        assert "data:image" in frame.locator("h1").evaluate("el=>getComputedStyle(el).backgroundImage")
        expect(frame.locator(".second")).to_be_hidden()
        frame.locator("label").click()
        expect(frame.locator(".second")).to_be_visible()
        expect(frame.locator("img")).to_have_count(4)
        assert frame.locator("img").evaluate_all(
            "els=>Promise.all(els.map(async e=>{await e.decode();return e.naturalWidth}))"
        )[-2:] == [32,37]
        p.locator(".cprev-switch").get_by_text("图片 4").click()
        p.get_by_role("button",name="上一张",exact=True).click()
        expect(p.locator(".cprev-tools output")).to_have_text("4 / 4")
        assert p.locator(".cprev-image img").evaluate("async e=>{await e.decode();return e.naturalWidth}") == 37
        p.locator(".cprev-switch").get_by_text("阅读视图").click()
        expect(frame.locator(".second")).to_be_visible()
        assert not errors and not external
        browser.close()
