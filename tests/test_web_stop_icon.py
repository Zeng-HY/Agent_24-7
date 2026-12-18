"""Offline regression tests for the conversation title bar's stop control."""
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ["static/" + app + "-ui.js" for app in ("activity", "claude", "deepseek")]

HARNESS = r"""
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const elements = [];
const noop = () => {};
function el(tag, className = '', textContent = '') {
    const node = {
        tag, className, textContent, disabled: false, hidden: false, dataset: {},
        classList: {toggle: noop}, children: [], attrs: {},
        setAttribute(key, value) { this.attrs[key] = String(value); },
        append(...nodes) { this.children.push(...nodes); },
        replaceChildren(...nodes) { this.children = nodes; },
        before: noop, after: noop, addEventListener: noop, querySelector: () => el('div')
    };
    elements.push(node);
    return node;
}
const page = {
    el, $: () => el('div'), document: {
        head: el('head'), body: el('body'), documentElement: el('html'),
        querySelector: () => el('div'), querySelectorAll: () => [], addEventListener: noop
    },
    crypto: require('node:crypto').webcrypto, icon: () => '', cur: null, overlays: [], EFFORT: {},
    setInterval: noop, setTimeout: noop, clearTimeout: noop, sending: false,
    localStorage: {getItem: () => null, removeItem: noop}, updateSendButton: noop,
    workspaceUI: {pendingQueue: () => [], queued: () => []},
    toast: noop, codexUI: {refresh: noop, setClaudeImages: noop}, chatKey: me => me.app + me.id,
    Agents: {cardLayout: app => app + '.v1', isGenericLayout: app => app === 'generic',
             can: () => true, canNow: () => true}
};
page.window = page;
vm.createContext(page);
for (const script of process.argv.slice(2)) {
    vm.runInContext(fs.readFileSync(script, 'utf8'), page, {filename: script});
}
const stops = elements.filter(node => node.className === 'stop-turn');
assert.equal(stops.length, 3);
const [activity, claude, deepseek] = stops;
for (const stop of stops) {
    assert.equal(stop.textContent, '');
    assert.equal(stop.type, 'button');
    assert.equal(stop.hidden, true);
    assert.equal(stop.title, '停止这一轮');
    assert.equal(stop.attrs['aria-label'], stop === activity ? '停止当前轮' : '停止这一轮');
}
assert.equal(deepseek.id, 'deepseekStop');

function state(button, disabled, busy) {
    assert.equal(button.textContent, '');
    assert.equal(button.disabled, disabled);
    assert.equal(button.attrs['aria-busy'], String(busy));
}
const running = {available: true, running: true, active_turn_id: 'turn', stop_token: 'stop',
                 queued: [{text: '消息', token: 'queue'}]};
async function failClick(button, endpoint, isIcon = true) {
    let rejectRequest, requested;
    page.api = path => {
        if (path.includes('/state?')) return Promise.resolve(running);
        requested = path;
        return new Promise((resolve, reject) => { rejectRequest = reject; });
    };
    assert.equal(button.hidden, false);
    const done = button.onclick();
    assert.equal(requested, endpoint);
    if (isIcon) state(button, true, true);
    rejectRequest(new Error('模拟停止请求失败'));
    await done;
    await new Promise(resolve => setImmediate(resolve));
}
async function run() {
    for (const app of ['codex', 'generic']) {
        page.cur = {app, id: 'chat'};
        page.activityUI.onControl(page.cur, running);
        state(activity, false, false);
        await failClick(activity, app === 'codex' ? '/api/codex/stop' : '/api/agents/generic/stop');
        state(activity, false, false);
    }
    page.cur = {app: 'claude', id: 'chat'};
    page.api = async () => running;
    await page.claudeUI.refresh(page.cur, true);
    state(claude, false, false);
    await failClick(claude, '/api/agents/claude/stop');
    state(claude, false, false);
    await page.claudeUI.refresh(page.cur, true);
    state(claude, false, false);
    const queued = elements.find(node => node.textContent === '立即补充');
    await failClick(queued, '/api/claude/choose', false);
    assert.equal(queued.disabled, true);
    assert.equal(queued.textContent, '结果未确认，请刷新选项');

    page.cur = {app: 'deepseek', id: 'chat'};
    await page.deepseekUI.refresh(page.cur);
    await failClick(deepseek, '/api/deepseek/stop');
    state(deepseek, false, false);
}
run().catch(err => { console.error(err); process.exitCode = 1; });
"""


class WebStopIconTests(unittest.TestCase):
    def run_node(self, *args, source=None):
        result = subprocess.run(["node", *args], cwd=ROOT, input=source, text=True,
                                encoding="utf-8", capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_js_syntax_valid(self):
        for script in SCRIPTS:
            with self.subTest(script=script):
                self.run_node("--check", script)

    def test_stop_turn_styles_and_icon_only_behavior(self):
        css = (ROOT / SCRIPTS[0]).read_text(encoding="utf-8")
        for selector, declarations in {
            ".stop-turn": ["display:inline-flex", "align-items:center", "justify-content:center",
                           "width:40px", "height:40px", "border-radius:999px",
                           "background:#fff1f2", "color:var(--red)"],
            ".stop-turn[hidden]": ["display:none"],
            ".stop-turn::before": ['content:""', "width:13px", "height:13px",
                                   "border-radius:3px", "background:currentColor"],
            ".stop-turn:disabled": ["opacity:.45"],
        }.items():
            with self.subTest(selector=selector):
                self.assertIn(selector + "{", css, selector)
                rule = css.split(selector + "{", 1)[1].split("}", 1)[0].split(";")
                for declaration in declarations:
                    self.assertIn(declaration, rule)
        self.run_node("-", *SCRIPTS, source=HARNESS)
