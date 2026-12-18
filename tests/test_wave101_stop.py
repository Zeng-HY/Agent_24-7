"""Offline tests for Wave 101 stop feedback, deduplication, session isolation, and draft/queue safety."""
from __future__ import annotations

import json
import subprocess
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect, sync_playwright

from agents import registry
from test_web_antigravity import ORIGIN, render_page, serve_static

ROOT = Path(__file__).resolve().parents[1]


def _run_node(source: str) -> dict:
    proc = subprocess.run(
        ["node", "-"],
        cwd=ROOT,
        input=source,
        text=True,
        encoding="utf-8",
        capture_output=True,
        timeout=20,
    )
    assert proc.returncode == 0, proc.stderr or proc.stdout
    lines = [line for line in proc.stdout.splitlines() if line.strip()]
    return json.loads(lines[-1]) if lines else {}


def _console_session(pw, *, apps, chats, route_handler):
    browser = pw.chromium.launch(channel="msedge", headless=True)
    page = browser.new_page(viewport={"width": 1360, "height": 840})
    page.set_default_timeout(6000)
    errors: list[str] = []
    page.on("pageerror", lambda err: errors.append(str(err)))
    machine = dict(name="测试工作站", apps=apps, agents=registry.manifests_for(apps), voice=False)

    def handle(route):
        url = urlsplit(route.request.url)
        path = url.path
        query = parse_qs(url.query)
        if path == "/":
            route.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
            return
        if serve_static(route, path):
            return
        if path == "/api/chats":
            route.fulfill(json={"items": chats, "total": len(chats)})
            return
        if route_handler(route, path, query):
            return
        route.fulfill(json={"items": [], "ok": True})

    page.route("**/*", handle)
    page.goto(ORIGIN + "/?console=1&embedded=1")
    page.wait_for_selector("#convList")
    return browser, page, errors


def test_stop_js_syntax_and_dedupe_guard():
    for rel in ("static/activity-ui.js", "static/console-input.js"):
        proc = subprocess.run(["node", "--check", rel], cwd=ROOT, capture_output=True, text=True, timeout=10)
        assert proc.returncode == 0, proc.stderr
    assert "停止当前轮" not in (ROOT / "static/console-input.js").read_text("utf-8")


def test_unit_dedupe_receipt_honesty_timeout_and_retry():
    """Fast Node VM test covering dedupe by (conv, turn), honest waiting receipts, timeout, and retry."""
    script = r"""
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const noop = () => {};
const timers = [];
function makeEl(tag, className = '', textContent = '') {
  return {
    tag, className, textContent, id: '', type: '', hidden: false, disabled: false, title: '',
    dataset: {}, attrs: {}, children: [],
    classList: { toggle: noop },
    setAttribute(k, v) { this.attrs[k] = String(v); },
    getAttribute(k) { return this.attrs[k] ?? null; },
    append(...nodes) { this.children.push(...nodes); },
    replaceChildren(...nodes) { this.children = nodes; },
    before: noop, after: noop, addEventListener: noop,
    querySelector: () => makeEl('div'),
  };
}
const created = [];
function el(tag, cls = '', text = '') {
  const node = makeEl(tag, cls, text);
  created.push(node);
  return node;
}

let apiCalls = [];
let toasts = [];
let loadConvCalls = 0;
let refreshCalls = 0;
let pendingApi = null;
let currentState = { available: true, running: true, active_turn_id: 'turn-1', recent_turns: [{ id: 'turn-1', status: 'inProgress' }] };

const page = {
  el,
  $: () => makeEl('div'),
  document: {
    head: makeEl('head'),
    body: makeEl('body'),
    documentElement: makeEl('html'),
    querySelector: () => makeEl('div'),
    querySelectorAll: () => [],
    addEventListener: noop,
  },
  crypto: require('node:crypto').webcrypto,
  cur: { app: 'codex', id: 'c1' },
  chatKey: me => me.app + ':' + me.id,
  Agents: {
    cardLayout: app => app + '.v1',
    isGenericLayout: app => app === 'antigravity',
    canNow: () => true,
  },
  toast: (msg, bad) => toasts.push({ msg, bad: !!bad }),
  updateSendButton: noop,
  loadConv: () => { loadConvCalls += 1; },
  listTouched: noop,
  codexUI: {
    refresh: async (me) => {
      refreshCalls += 1;
      page.activityUI.onControl(me, currentState);
    },
  },
  genericAgentUI: {
    refresh: async (me) => {
      refreshCalls += 1;
      page.activityUI.onControl(me, currentState);
    },
  },
  setTimeout: (fn, ms) => {
    const id = timers.length + 1;
    timers.push({ id, fn, ms, cleared: false });
    return id;
  },
  clearTimeout: id => {
    const t = timers.find(item => item.id === id);
    if (t) t.cleared = true;
  },
  api: (url, body) => {
    apiCalls.push({ url, body });
    return new Promise((resolve, reject) => { pendingApi = { resolve, reject }; });
  },
};
page.window = page;
vm.createContext(page);
vm.runInContext(fs.readFileSync('static/activity-ui.js', 'utf8'), page, { filename: 'static/activity-ui.js' });

const stopBtn = created.find(n => n.className === 'stop-turn');
const statusBar = created.find(n => n.id === 'stopStatusBar');
const statusText = created.find(n => n.className === 'stop-status-text');
const retryBtn = created.find(n => n.className === 'stop-status-retry');

(async () => {
  // 1. Codex running -> click stop -> immediate visible feedback + dedupe while requesting
  page.activityUI.onControl(page.cur, currentState);
  const p1 = stopBtn.onclick();
  assert.equal(apiCalls.length, 1);
  assert.equal(stopBtn.disabled, true);
  assert.equal(stopBtn.attrs['aria-busy'], 'true');
  assert.equal(statusBar.hidden, false);
  assert.equal(statusBar.dataset.state, 'stopping');
  assert.equal(statusText.textContent, '正在停止这一轮…');
  assert.equal(page.activityUI.isStopping(page.cur), true);

  // Second click for same (conv, turn) is deduplicated
  await stopBtn.onclick();
  assert.equal(apiCalls.length, 1);

  // Receipt says accepted only (not ended), state still running -> stays waiting, never claims stopped
  pendingApi.resolve({ ok: true, accepted: true, text: '已请求停止，等待当前步骤结束后停下' });
  await p1;
  assert.equal(toasts.length, 0);
  assert.equal(statusBar.hidden, false);
  assert.equal(statusBar.dataset.state, 'waiting');
  assert.equal(statusText.textContent, '已请求停止，等待当前步骤结束后停下');
  assert.equal(stopBtn.disabled, true);
  assert.equal(retryBtn.hidden, true);

  // Clicking again during waiting for same turn is still deduplicated
  await stopBtn.onclick();
  assert.equal(apiCalls.length, 1);

  // Exhaust poll window while still running -> transitions to timeout and allows retry
  for (let i = 0; i < 20; i++) {
    const next = timers.find(t => !t.cleared);
    if (!next) break;
    next.cleared = true;
    await next.fn();
  }
  assert.equal(statusBar.dataset.state, 'timeout');
  assert.equal(stopBtn.disabled, false);
  assert.equal(retryBtn.hidden, false);
  assert.equal(page.activityUI.isStopping(page.cur), false);

  // Retry via inline Retry button -> sends a new operation_id
  const p2 = retryBtn.onclick();
  assert.equal(apiCalls.length, 2);
  assert.notEqual(apiCalls[0].body.operation_id, apiCalls[1].body.operation_id);
  currentState = { available: true, running: false, active_turn_id: null, recent_turns: [{ id: 'turn-1', status: 'interrupted' }] };
  pendingApi.resolve({ ok: true, accepted: true, text: '已请求停止，等待当前步骤结束后停下' });
  await p2;
  assert.equal(statusBar.hidden, true);
  assert.equal(loadConvCalls, 1);
  assert.equal(toasts.at(-1).msg, '当前轮已停止');

  // 2. Generic (antigravity) receipt claims "已让 Antigravity 停下" while state is STILL running -> do not claim stopped!
  toasts = [];
  apiCalls = [];
  loadConvCalls = 0;
  page.cur = { app: 'antigravity', id: 'ag-1' };
  currentState = { available: true, running: true, status: 'running', turn_id: '', turn_started: 1700000001 };
  page.activityUI.onOpen(page.cur);
  page.activityUI.onControl(page.cur, currentState);
  const p3 = stopBtn.onclick();
  assert.equal(apiCalls.length, 1);
  assert.equal(apiCalls[0].url, '/api/agents/antigravity/stop');
  pendingApi.resolve({ ok: true, text: '已让 Antigravity 停下' });
  await p3;
  assert.equal(toasts.length, 0);
  assert.equal(statusBar.hidden, false);
  assert.equal(statusBar.dataset.state, 'waiting');
  assert.equal(statusText.textContent, '已发送停止请求，正在等待确认…');

  // Once fresh poll sees running: false -> confirms & refreshes
  currentState = { available: true, running: false, status: 'idle', turn_id: '', turn_started: 1700000001 };
  const pollTimer = timers.find(t => !t.cleared);
  assert.ok(pollTimer);
  pollTimer.cleared = true;
  await pollTimer.fn();
  assert.equal(statusBar.hidden, true);
  assert.equal(loadConvCalls, 1);
  assert.equal(toasts.at(-1).msg, '当前轮已停止');

  console.log(JSON.stringify({ ok: true, refreshCalls }));
})().catch(err => { console.error(err); process.exit(1); });
"""
    result = _run_node(script)
    assert result["ok"] is True


def test_console_codex_stop_feedback_confirm_and_draft_queue_safety():
    """Real console DOM: immediate stopping feedback, honest waiting receipt, draft/queue blocked without loss, confirm refreshes."""
    apps = ["codex"]
    chats = [dict(app="codex", id="c-1", status="running", title="Codex 运行中", preview="正在处理",
                  folder="Work", cwd="D:/Work", updated=1796890000000)]
    codex_state = dict(
        available=True, running=True, status="running", active_turn_id="turn-a",
        recent_turns=[{"id": "turn-a", "status": "inProgress"}],
        settings={"model": "gpt-5", "mode": "default", "effort": "high"},
        questions=[], queued=[{"id": "q-1", "text": "已有排队消息", "status": "queued"}], queue_available=True,
    )
    stop_requests: list[dict] = []
    send_requests: list[dict] = []
    queue_requests: list[dict] = []
    chat_reads: list[str] = []

    def handle(route, path, query):
        if path == "/api/chat":
            chat_reads.append(query["id"][0])
            route.fulfill(json={**chats[0], "status": "running" if codex_state["running"] else "idle",
                                "messages": [{"id": "m1", "role": "assistant", "text": "输出中"}]})
            return True
        if path.endswith("/state"):
            route.fulfill(json=codex_state)
            return True
        if path in ("/api/codex/stop", "/api/agents/codex/stop"):
            stop_requests.append(route.request.post_data_json)
            route.fulfill(json={"ok": True, "accepted": True, "turn_id": "turn-a",
                                "text": "已请求停止，等待当前步骤结束后停下"})
            return True
        if path.endswith("/send"):
            send_requests.append(route.request.post_data_json)
            route.fulfill(json={"ok": True, "delivered_as": "send"})
            return True
        if "queue" in path:
            queue_requests.append(route.request.post_data_json)
            route.fulfill(json={"ok": True})
            return True
        return False

    with sync_playwright() as pw:
        browser, page, errors = _console_session(pw, apps=apps, chats=chats, route_handler=handle)
        try:
            page.locator('#convList [data-key="codex:c-1"]').click()
            stop_btn = page.locator(".cv-row .stop-turn:visible")
            expect(stop_btn).to_have_count(1)
            expect(page.locator("#codexQueue")).to_contain_text("已有排队消息")

            # Click stop -> enters waiting state (never claims stopped while state.running is still true)
            stop_btn.click()
            status_bar = page.locator("#stopStatusBar")
            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "waiting")
            expect(status_bar).to_contain_text("已请求停止，等待当前步骤结束后停下")
            expect(stop_btn).to_be_disabled()
            assert len(stop_requests) == 1

            # Programmatic duplicate click for same turn is deduplicated
            page.evaluate("() => window.activityUI.requestStop(cur, controlStateFor(cur))")
            page.wait_for_timeout(150)
            assert len(stop_requests) == 1

            # Type a draft while stopping -> draft is preserved, Enter & Ctrl+Enter do NOT send or queue!
            area = page.locator("#cvText")
            area.fill("停完后再发的草稿")
            expect(page.locator("#cvBtn")).to_be_disabled()
            expect(page.locator("#cvQueueBtn")).to_be_hidden()
            area.press("Enter")
            area.press("Control+Enter")
            page.wait_for_timeout(150)
            assert send_requests == []
            assert queue_requests == []
            assert area.input_value() == "停完后再发的草稿"
            expect(page.locator("#codexQueue")).to_contain_text("已有排队消息")

            # Backend now confirms turn interrupted -> status clears, toast confirms, conversation reloads, draft intact!
            reads_before = len(chat_reads)
            codex_state.update(
                running=False, status="idle", active_turn_id=None,
                recent_turns=[{"id": "turn-a", "status": "interrupted"}],
            )
            expect(status_bar).to_be_hidden()
            expect(page.locator("#toast")).to_contain_text("当前轮已停止")
            page.wait_for_function("() => !window.activityUI.isStopping(cur)")
            assert len(chat_reads) > reads_before
            assert area.input_value() == "停完后再发的草稿"
            expect(page.locator("#cvBtn")).to_be_enabled()
            assert send_requests == []
            assert errors == []
        finally:
            browser.close()


def test_console_failure_retry_and_cross_conversation_isolation():
    """Failure is retryable (via stop button or inline Retry); switching conversations never leaks stop state."""
    apps = ["codex", "antigravity"]
    chats = [
        dict(app="codex", id="same-id", status="running", title="会话 A", preview="A",
             folder="Work", cwd="D:/Work", updated=1796890002000),
        dict(app="antigravity", id="same-id", status="running", title="会话 B", preview="B",
             folder="Work", cwd="D:/Work", updated=1796890001000),
    ]
    states = {
        "codex": dict(
            available=True, running=True, status="running", active_turn_id="turn-a",
            recent_turns=[{"id": "turn-a", "status": "inProgress"}],
            settings={"model": "gpt-5", "mode": "default", "effort": "high"}, questions=[],
        ),
        "antigravity": dict(
            available=True, running=True, status="running", turn_id="", turn_started=1700000100,
            settings={}, questions=[],
        ),
    }
    codex_stop_calls: list[dict] = []
    ag_stop_calls: list[dict] = []

    def handle(route, path, query):
        if path == "/api/chat":
            app = query["app"][0]
            chat = next(c for c in chats if c["app"] == app)
            route.fulfill(json={**chat, "messages": [{"id": "m1", "role": "assistant", "text": app}]})
            return True
        if path.endswith("/state"):
            app = "codex" if "codex" in path else "antigravity"
            route.fulfill(json=states[app])
            return True
        if path.endswith("/choices"):
            route.fulfill(json={"permission": {"source": "global", "effective_label": "自动", "options": []},
                                "model": {"current": "gemini", "options": []}})
            return True
        if path in ("/api/codex/stop", "/api/agents/codex/stop"):
            codex_stop_calls.append(route.request.post_data_json)
            if len(codex_stop_calls) == 1:
                route.fulfill(status=502, json={"error": "通道暂时不可用"})
            else:
                states["codex"].update(running=False, status="idle", active_turn_id=None,
                                       recent_turns=[{"id": "turn-a", "status": "interrupted"}])
                route.fulfill(json={"ok": True, "accepted": True, "turn_id": "turn-a",
                                    "text": "已请求停止，等待轮次状态确认"})
            return True
        if path == "/api/agents/antigravity/stop":
            ag_stop_calls.append(route.request.post_data_json)
            route.fulfill(json={"ok": True, "text": "已让 Antigravity 停下"})
            return True
        return False

    with sync_playwright() as pw:
        browser, page, errors = _console_session(pw, apps=apps, chats=chats, route_handler=handle)
        try:
            # Open Codex (same-id) and fail stop -> retryable state shown
            page.locator('#convList [data-key="codex:same-id"]').click()
            stop_btn = page.locator(".cv-row .stop-turn:visible")
            expect(stop_btn).to_have_count(1)
            stop_btn.click()

            status_bar = page.locator("#stopStatusBar")
            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "failed")
            expect(status_bar).to_contain_text("通道暂时不可用")
            expect(status_bar.locator(".stop-status-retry")).to_be_visible()
            expect(stop_btn).to_be_enabled()

            # Switch to Antigravity (same-id!) -> MUST NOT inherit Codex's failure state!
            page.locator('#convList [data-key="antigravity:same-id"]').click()
            expect(status_bar).to_be_hidden()
            expect(stop_btn).to_have_count(1)
            expect(stop_btn).to_be_enabled()
            expect(stop_btn).to_have_attribute("aria-busy", "false")

            # Click stop on Antigravity (remains running) -> honest waiting state
            stop_btn.click()
            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "waiting")
            expect(status_bar).to_contain_text("已发送停止请求，正在等待确认")
            assert len(ag_stop_calls) == 1

            # Switch back to Codex (same-id) -> Codex still shows its own failed retryable state, NOT Antigravity's waiting!
            page.locator('#convList [data-key="codex:same-id"]').click()
            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "failed")
            expect(status_bar.locator(".stop-status-retry")).to_be_visible()

            # Retry Codex stop -> succeeds and confirms!
            status_bar.locator(".stop-status-retry").click()
            expect(status_bar).to_be_hidden()
            expect(page.locator("#toast")).to_contain_text("当前轮已停止")
            assert len(codex_stop_calls) == 2
            assert codex_stop_calls[0]["operation_id"] != codex_stop_calls[1]["operation_id"]
            assert errors == []
        finally:
            browser.close()


def test_console_claude_and_deepseek_unified_stop_channels():
    """Claude uses /api/agents/claude/stop (works for SDK + hook/desktop); DeepSeek uses /api/deepseek/stop; both show honest waiting & confirm."""
    apps = ["claude", "deepseek"]
    chats = [
        dict(app="claude", id="cl-1", status="running", title="Claude 运行中", preview="cl",
             folder="Work", cwd="D:/Work", updated=1796890002000),
        dict(app="deepseek", id="ds-1", status="running", title="DeepSeek 运行中", preview="ds",
             folder="Work", cwd="D:/Work", updated=1796890001000),
    ]
    states = {
        "claude": dict(
            available=True, running=True, status="running", backend_managed=True,
            stop_token="sdk-tok-1", stop_revision=101,
            settings={"model": "claude-opus"}, queued=[], actions=[],
        ),
        "deepseek": dict(
            available=True, running=True, status="running", turn_id="7",
            settings={"model": "deepseek-reasoner"}, queued=[{"id": "dq-1", "text": "DS排队消息"}],
            questions=[], interactions=[], subagents=[],
        ),
    }
    stop_calls: list[tuple[str, dict]] = []

    def handle(route, path, query):
        if path == "/api/chat":
            app = query["app"][0]
            chat = next(c for c in chats if c["app"] == app)
            route.fulfill(json={**chat, "messages": [{"id": "m1", "role": "assistant", "text": app}]})
            return True
        if path.endswith("/state"):
            app = "claude" if "claude" in path else "deepseek"
            route.fulfill(json=states[app])
            return True
        if path == "/api/deepseek/models":
            route.fulfill(json={"groups": []})
            return True
        if path == "/api/agents/claude/stop":
            stop_calls.append((path, route.request.post_data_json))
            route.fulfill(json={"ok": True, "stopped": True})
            return True
        if path == "/api/claude/choose":
            raise AssertionError("Desktop console should route Claude stop via /api/agents/claude/stop")
        if path in ("/api/deepseek/stop", "/api/agents/deepseek/stop"):
            stop_calls.append((path, route.request.post_data_json))
            route.fulfill(json={})
            return True
        return False

    with sync_playwright() as pw:
        browser, page, errors = _console_session(pw, apps=apps, chats=chats, route_handler=handle)
        try:
            # 1. Claude SDK stop -> routes through /api/agents/claude/stop, waits honestly until running=false
            page.locator('#convList [data-key="claude:cl-1"]').click()
            stop_btn = page.locator(".cv-row .stop-turn:visible")
            expect(stop_btn).to_have_count(1)
            stop_btn.click()

            status_bar = page.locator("#stopStatusBar")
            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "waiting")
            expect(status_bar).to_contain_text("已发送停止请求，正在等待确认")
            assert stop_calls == [("/api/agents/claude/stop", {"id": "cl-1", "token": "sdk-tok-1"})]

            # Confirm Claude stopped
            states["claude"].update(running=False, status="idle", stop_token=None)
            expect(status_bar).to_be_hidden()
            expect(page.locator("#toast")).to_contain_text("当前轮已停止")

            # 2. DeepSeek stop -> honest waiting text preserving queued note, then confirms
            page.locator('#convList [data-key="deepseek:ds-1"]').click()
            ds_stop = page.locator(".cv-row #deepseekStop:visible")
            expect(ds_stop).to_have_count(1)
            ds_stop.click()

            expect(status_bar).to_be_visible()
            expect(status_bar).to_have_attribute("data-state", "waiting")
            expect(status_bar).to_contain_text("排队消息仍保留")
            expect(ds_stop).to_be_disabled()
            assert stop_calls[-1] == ("/api/deepseek/stop", {"id": "ds-1", "expected_turn": "7"})

            # Confirm DeepSeek stopped -> clears status and keeps queued item untouched
            states["deepseek"].update(running=False, status="idle")
            expect(status_bar).to_be_hidden()
            expect(page.locator("#toast")).to_contain_text("当前轮已停止")
            expect(page.locator("#deepseekQueue")).to_contain_text("DS排队消息")
            assert errors == []
        finally:
            browser.close()
