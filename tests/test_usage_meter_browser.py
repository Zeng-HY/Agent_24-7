import os
from pathlib import Path

import pytest
from playwright.sync_api import expect, sync_playwright

STATIC = Path(__file__).resolve().parents[1] / "static"


@pytest.fixture(scope="module")
def browser():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome")
        yield browser
        browser.close()


@pytest.fixture
def page(browser):
    page = browser.new_page(viewport=dict(width=900, height=650))
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)
    page.set_content("""<html data-console="1" data-theme="light"><style>
      html {--mono-font:system-ui;--text:#182034;--card:white;--line:#ddd;--blue:#3877c9;--red:#d32d41;--muted:#686d74}
      html[data-theme=dark] {--text:#eee;--card:#24272a;--line:#555;--muted:#bbb;background:#181a1c}
      #cvBtn {order:4;width:32px;height:32px;border:0;border-radius:50%;background:var(--text);color:var(--card)}
      .cv-row {display:flex;position:absolute;bottom:30px;right:20px;width:550px}
      </style><div class="cv-row"><textarea id="cvText"></textarea><button id="cvBtn" aria-label="发送">↑</button></div>
      <button id="ctxRing"></button><script>let cur=null,lastRuntime=null;</script></html>""")
    page.evaluate("""() => {
      window.calls=[]; window.statusCalls=0;
      window.Agents={can:(app,cap)=>cap===(app==='deepseek' ? 'balance' : 'usage'),
        name:app=>({codex:'Codex',claude:'Claude',antigravity:'Antigravity',deepseek:'DeepSeek'})[app]};
      window.api=async(path, body, timeout)=>{
        calls.push(path);
        if(body!==null || timeout!==15000) throw Error('unexpected arguments');
        if(window.failure) throw Error(failure);
        return window.reply;
      };
      window.openRuntime=()=>statusCalls++;
    }""")
    page.clock.install()
    page.add_style_tag(path=str(STATIC / "usage-meter.css"))
    page.add_script_tag(path=str(STATIC / "usage-meter.js"))
    yield page
    page.close()
    assert not errors


def window(kind, name, percent, active=True):
    return dict(kind=kind, name=name, used_percent=percent, active=active)


def select(page, app, runtime, windows):
    page.evaluate("""([app,r,windows])=>{
      cur={app,id:'c1'};lastRuntime=r;
      reply={available:true,source:'cache',as_of:Date.now(),windows};
    }""", [app, runtime, windows])
    page.clock.run_for(1100)


def test_mount_and_poll(page):
    button = page.locator("#usageMeter")
    expect(button).to_be_hidden()
    expect(page.locator("html")).to_have_attribute("data-usage-meter", "1")
    expect(page.locator("#usageMeter + #cvBtn")).to_have_count(1)
    expect(page.locator("#ctxRing")).to_have_css("display", "none")
    select(page, "codex", dict(context_state="available", percent=23, used_tokens=190000, context_window=828400),
           [window("5h", "5 小时", 62), window("weekly", "每周", 31)])
    path = "/api/agents/codex/usage"
    assert page.evaluate("calls") == [path]
    expect(page.locator(".usage-ctx")).to_have_text("23%")
    expect(page.locator(".usage-quota")).to_have_text("5小时 62%")
    assert button.get_attribute("aria-label") == "Codex · 上下文约 23%；5 小时额度已用 62%"
    page.evaluate("cur.id='c2'")
    page.clock.run_for(1100)
    assert page.evaluate("calls") == [path]
    page.clock.run_for(60000)
    assert page.evaluate("calls") == [path]*2
    page.evaluate("""() => {window.hide=true; Object.defineProperty(document,'hidden',{get:()=>hide})}""")
    page.clock.run_for(120000)
    assert page.evaluate("calls") == [path]*2
    page.evaluate("hide=false;document.dispatchEvent(new Event('visibilitychange'))")
    assert page.evaluate("calls") == [path]*3


def test_claude_panel(page):
    select(page, "claude", dict(context_state="available", percent=16, used_tokens=158379, context_window=1000000),
           [window("weekly", "每周（全部模型）", 10), window("weekly", "每周（Fable）", 0, False)])
    expect(page.locator(".usage-quota")).to_have_text("本周 10%")
    button = page.locator("#usageMeter")
    button.press("Enter")
    panel = page.get_by_role("dialog")
    for label in ["上下文", "158k / 1M tokens", "Claude 额度", "每周（全部模型）"]:
        expect(panel).to_contain_text(label)
    expect(panel.locator(".is-inactive")).to_contain_text("每周（Fable）")
    folder = os.environ.get("USAGE_METER_SCREENSHOTS")
    if folder:
        for theme in ("light", "dark"):
            page.evaluate("theme=>document.documentElement.dataset.theme=theme", theme)
            page.screenshot(path=str(Path(folder) / f"claude-{theme}.png"))
    panel.press("Escape")
    expect(panel).to_have_count(0)
    expect(button).to_be_focused()
    button.click()
    page.get_by_text("刷新", exact=True).click()
    assert page.evaluate("calls.at(-1)") == "/api/agents/claude/usage?live=1"
    page.get_by_text("会话状态", exact=True).click()
    assert page.evaluate("statusCalls") == 1
    expect(panel).to_have_count(0)


def test_antigravity(page):
    select(page, "antigravity", {}, [window("5h", "Gemini 模型 · 5 小时", 40), window("weekly", "Gemini 模型 · 每周", 20),
                                    window("5h", "Claude 和 GPT 模型 · 5 小时", 85),
                                    window("weekly", "Claude 和 GPT 模型 · 每周", 50)])
    expect(page.locator(".usage-ring.is-empty")).to_have_count(1)
    expect(page.locator(".usage-quota")).to_have_text("5小时 85%")
    expect(page.locator(".usage-quota")).to_have_attribute("data-level", "warn")
    page.locator("#usageMeter").click()
    expect(page.locator(".usage-window")).to_have_count(4)
    expect(page.get_by_role("dialog")).to_contain_text("Antigravity 的上下文占比还读不到")


def test_deepseek_keyboard(page):
    page.evaluate("Agents.can=()=>false")
    select(page, "deepseek", dict(context_state="available", percent=45), [])
    expect(page.locator(".usage-ctx")).to_have_text("45%")
    page.locator("#usageMeter").click()
    expect(page.get_by_role("dialog")).to_contain_text("DeepSeek 按用量计费，没有订阅额度")
    assert page.evaluate("calls") == []
    assert page.locator("#cvText").evaluate("""el=>el.dispatchEvent(new KeyboardEvent('keydown',
      {key:'Enter',bubbles:true,cancelable:true}))""")


def test_levels_and_compact(page):
    select(page, "codex", dict(context_state="available", percent=96), [window("5h", "5 小时", 80)])
    expect(page.locator(".usage-ring")).to_have_attribute("data-level", "crit")
    quota = page.locator(".usage-quota")
    expect(quota).to_have_attribute("data-level", "warn")
    page.evaluate("reply.windows[0].used_percent=79;usageMeter.refresh(true)")
    assert quota.get_attribute("data-level") is None
    page.locator(".cv-row").evaluate("el=>el.style.width='400px'")
    page.clock.run_for(1100)
    expect(page.locator("#usageMeter.is-compact")).to_have_count(1)
    expect(page.locator(".usage-ctx")).to_be_hidden()
    expect(quota).to_be_visible()


def test_error(page):
    page.evaluate("window.failure='电脑 15 秒没回应'")
    select(page, "codex", {}, [])
    page.locator("#usageMeter").click()
    panel = page.get_by_role("dialog")
    expect(panel).to_contain_text("读取失败：电脑 15 秒没回应")
    reason = "电脑上还没有 Codex 的用量记录（用一次 Codex 就会有）"
    page.evaluate("reason=>{failure=null;reply={available:false,reason}}", reason)
    page.get_by_text("刷新", exact=True).click()
    expect(panel).to_contain_text(reason)


@pytest.mark.parametrize("theme", ["light", "dark"])
def test_balance(page, theme):
    page.evaluate("""theme => {
      document.documentElement.dataset.theme = theme;
      cur = {app:'deepseek', id:'c1'};
      lastRuntime = {context_state:'available', percent:37.4};
      reply = {available:true, as_of:Date.now(), wallets:[
        {kind:'normal', currency:'CNY', balance:'12.345'},
        {kind:'bonus', currency:'USD', balance:'5'}]};
    }""", theme)
    page.clock.run_for(1100)
    path = "/api/agents/deepseek/balance"
    assert page.evaluate("calls") == [path]
    button = page.locator("#usageMeter")
    expect(button).to_have_attribute("aria-label", "上下文 37%，DeepSeek 余额 ¥12.35")
    expect(page.locator(".usage-ctx")).to_have_text("37%")
    expect(page.locator(".usage-quota")).to_have_text("余额 ¥12.35")
    assert page.locator(".usage-quota").get_attribute("data-level") is None
    button.click()
    panel = page.get_by_role("dialog")
    expect(panel).to_contain_text("DeepSeek 余额")
    expect(panel).to_contain_text("按用量计费，没有订阅额度")
    expect(panel.locator(".usage-wallet span")).to_have_text(["充值余额", "¥12.35", "赠送余额", "$5.00"])
    expect(panel.locator("section").nth(1).locator(".usage-bar")).to_have_count(0)
    folder = os.environ.get("USAGE_METER_SCREENSHOTS")
    if folder:
        page.screenshot(path=str(Path(folder) / f"ds-{theme}.png"))
    page.evaluate("reply.stale=true")
    panel.get_by_text("刷新").click()
    assert page.evaluate("calls") == [path, path + "?live=1"]
    expect(panel).to_contain_text("余额是上次读到的")
    page.evaluate("reply={available:false, reason:'暂时无法读取'}")
    panel.get_by_text("刷新").click()
    expect(page.locator(".usage-quota")).to_be_empty()
    expect(panel).to_contain_text("暂时无法读取")


@pytest.mark.parametrize("theme", ["light", "dark"])
def test_antigravity_context(page, theme):
    page.evaluate("theme => document.documentElement.dataset.theme=theme", theme)
    select(page, "antigravity", dict(context_state="available", percent=3.9, used_tokens=41000,
                                    context_window=1048576), [window("5h", "5 小时", 32)])
    expect(page.locator(".usage-ring:not(.is-empty)")).to_be_visible()
    expect(page.locator(".usage-ctx")).to_have_text("4%")
    page.locator("#usageMeter").click()
    expect(page.get_by_role("dialog")).to_contain_text("41k / 1.0M tokens")
    folder = os.environ.get("USAGE_METER_SCREENSHOTS")
    if folder and theme == "light":
        page.screenshot(path=str(Path(folder) / "ag-light.png"))
