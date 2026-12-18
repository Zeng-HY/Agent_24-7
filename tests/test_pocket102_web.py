"""Offline Edge browser tests for Wave 102 mobile web composer & Codex actions."""
from __future__ import annotations

import json
from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

import remote
from agents import registry as agent_registry
from motion_check import ORIGIN, handle
from test_reading_tools import edge  # noqa: F401
from test_web_antigravity import render_page, serve_static


MODELS = [
    {"id": "astra", "name": "Astra", "efforts": ["low", "medium", "high", "persistent"], "default_effort": "high"},
    {"id": "medium-only", "name": "Mid", "efforts": ["medium", "persistent"]},
    {"id": "older", "name": "Older", "efforts": ["medium"], "default_effort": "medium"},
]


def skill_row(app: str, name: str, *, scope: str = "个人技能", description: str = "", version: str = "1:1") -> dict:
    return {
        "kind": "skill",
        "id": f"{app}:{scope}:{name}",
        "app": app,
        "name": name,
        "description": description or f"{app} 技能 {name}",
        "scope": scope,
        "version": version,
    }


def cmd_row(name: str, *, title: str = "", detail: str = "", input_hint: str = "", scope: str = "内置命令") -> dict:
    return {
        "name": name,
        "text": "/" + name,
        "title": title,
        "detail": detail,
        "input": input_hint,
        "scope": scope,
    }


def paginate(rows: list[dict], offset: int, scan_id: str) -> dict:
    page = rows[offset:offset + 30]
    return {
        "items": page,
        "has_more": offset + 30 < len(rows),
        "next_offset": offset + 30,
        "total": len(rows),
        "scan_id": scan_id,
        "scan_status": "complete",
    }


class PocketHarness:
    def __init__(self, page, *, console: bool = False):
        self.page = page
        self.console = console
        self.errors: list[str] = []
        self.command_calls: list[dict] = []
        self.ref_calls: list[dict] = []
        self.codex_sends: list[dict] = []
        self.codex_stops: list[dict] = []
        self.receipt_calls: list[dict] = []

        self.chat_runtimes: dict[str, dict] = {}
        self.chat_messages: dict[str, list[dict]] = {}
        self.codex_states: dict[str, dict] = {}
        self.commands_handler = lambda q: {"items": []}
        self.refs_handler = lambda q: {"items": [], "has_more": False, "next_offset": 30, "total": 0}
        self.codex_send_handler = self._default_codex_send
        self.codex_receipt_handler = lambda q: {"state": "unknown"}
        self.codex_stop_handler = lambda body: {"ok": True, "accepted": True, "ended": False, "text": "已发出中断，等待确认。"}

        page.on("pageerror", lambda err: self.errors.append(str(err)))
        page.route("**/*", self._route)

    def _default_codex_send(self, body: dict):
        text = str(body.get("text") or "").strip()
        if text == "/compact":
            return {"ok": True, "accepted": True, "intent": "command", "command": "/compact", "text": "已请求原生压缩，等待完成。"}
        if text == "/goal status":
            return {"ok": True, "accepted": True, "intent": "command", "command": "/goal", "text": "当前目标：完成移动端回归"}
        if text == "/goal pause":
            return {"ok": True, "accepted": True, "intent": "command", "command": "/goal", "text": "已暂停目标"}
        if text == "/goal resume":
            return {"ok": True, "accepted": True, "intent": "command", "command": "/goal", "text": "已恢复目标"}
        if text == "/goal clear":
            return {"ok": True, "accepted": True, "intent": "command", "command": "/goal", "text": "已清除目标"}
        return {
            "ok": True,
            "accepted": True,
            "delivery_state": "accepted",
            "intent": "start",
            "text": "已交给 Codex",
            "request_id": body.get("request_id", ""),
        }

    def _manifests(self) -> list[dict]:
        out = []
        for ident in ("codex", "claude", "deepseek", "antigravity"):
            manifest = dict(agent_registry.get(ident).manifest())
            caps = dict(manifest.get("capabilities") or {})
            caps["new"] = True
            manifest["capabilities"] = caps
            out.append(manifest)
        return out

    def _route(self, route, request):
        url = urlsplit(request.url)
        if url.netloc != urlsplit(ORIGIN).netloc:
            return route.abort()
        path = url.path
        q = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}

        if path == "/":
            machine = {
                "name": "测试电脑",
                "apps": ["codex", "claude", "deepseek", "antigravity"],
                "agents": self._manifests(),
                "voice": False,
                "version": remote.VERSION,
            }
            return route.fulfill(content_type="text/html; charset=utf-8", body=render_page(machine))
        if path == "/api/status":
            return route.fulfill(json={"ok": True, "list_revision": 1})
        if path == "/api/console/layout":
            return route.fulfill(json={"groups": [], "order": [], "meta_cache": {}, "revision": "r1"})
        if path == "/api/chats":
            return route.fulfill(json={"items": [
                {"app": "codex", "id": "cx-1", "title": "Codex 对话一", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323050000, "status": "idle"},
                {"app": "codex", "id": "cx-2", "title": "Codex 对话二", "folder": "projB", "cwd": "D:\\Synth\\projB", "updated": 1767323040000, "status": "idle"},
                {"app": "claude", "id": "cl-1", "title": "Claude 对话", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323030000, "status": "idle"},
                {"app": "deepseek", "id": "ds-1", "title": "DeepSeek 对话", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323020000, "status": "idle"},
                {"app": "antigravity", "id": "ag-1", "title": "Antigravity 对话", "folder": "projA", "cwd": "D:\\Synth\\projA", "updated": 1767323010000, "status": "idle"},
            ], "total": 5, "has_more": False})
        if path == "/api/chat":
            app, cid = q.get("app", "codex"), q.get("id", "cx-1")
            cwd = "D:\\Synth\\projB" if cid == "cx-2" else "D:\\Synth\\projA"
            runtime = self.chat_runtimes.get(f"{app}:{cid}", {})
            messages = self.chat_messages.get(f"{app}:{cid}", [])
            return route.fulfill(json={
                "app": app, "id": cid, "title": f"{app}:{cid}", "folder": cwd.rsplit("\\", 1)[-1],
                "cwd": cwd, "status": "idle", "messages": messages, "has_more": False, "has_newer": False,
                "runtime": runtime,
            })
        if path == "/api/events":
            return route.fulfill(status=404, body="{}")
        if path == "/api/codex/state":
            cid = q.get("id", "cx-1")
            state = self.codex_states.get(cid, {
                "available": True, "route": "apptools", "running": False, "status": "idle",
                "settings": {"model": "astra", "effort": "high", "mode": "default"},
                "catalog": {"models": MODELS}, "questions": [], "compacting": False,
                "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
            })
            return route.fulfill(json=state)
        if path == "/api/codex/attachments":
            ids = [x for x in q.get("ids", "").split(",") if x]
            return route.fulfill(json={"items": [{"id": ident, "name": f"{ident}.png", "thumbnail": "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="} for ident in ids]})
        if path in ("/api/codex/send", "/api/agents/codex/send"):
            body = request.post_data_json
            self.codex_sends.append(body)
            res = self.codex_send_handler(body)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if path in ("/api/codex/receipt", "/api/agents/codex/receipt"):
            self.receipt_calls.append(q)
            res = self.codex_receipt_handler(q)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if path in ("/api/codex/stop", "/api/agents/codex/stop"):
            body = request.post_data_json
            self.codex_stops.append(body)
            res = self.codex_stop_handler(body)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if path.endswith("/state"):
            return route.fulfill(json={"available": True, "running": False, "status": "idle", "settings": {}, "questions": []})
        if path == "/api/composer/commands":
            self.command_calls.append(q)
            res = self.commands_handler(q)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if path == "/api/composer/references":
            self.ref_calls.append(q)
            res = self.refs_handler(q)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if path == "/api/chat/resolve":
            return route.fulfill(json={"items": []})
        if not path.startswith("/api/") and serve_static(route, path):
            return
        return handle(route, request)

    def open(self):
        if self.console:
            self.page.set_viewport_size({"width": 1280, "height": 800})
            self.page.goto(ORIGIN + "/?console=1")
            self.page.wait_for_function("!!window.consoleUI && !!window.codexUI && !!window.referencesUI")
        else:
            self.page.set_viewport_size({"width": 390, "height": 844})
            self.page.goto(ORIGIN + "/")
            self.page.wait_for_function("!!window.codexUI && !!window.referencesUI && !window.consoleUI")

    def open_chat(self, app: str, cid: str, cwd: str = "D:\\Synth\\projA"):
        self.page.evaluate(
            "c => openConv(c)",
            {"app": app, "id": cid, "title": f"{app}:{cid}", "folder": cwd.rsplit("\\", 1)[-1], "cwd": cwd},
        )
        self.page.locator("#cvText").wait_for()


@pytest.fixture
def phone(edge):  # noqa: F811
    context = edge.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True, reduced_motion="reduce")
    page = context.new_page()
    h = PocketHarness(page, console=False)
    try:
        h.open()
        yield h
        assert h.errors == []
    finally:
        context.close()


@pytest.fixture
def desk(edge):  # noqa: F811
    context = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = context.new_page()
    h = PocketHarness(page, console=True)
    try:
        h.open()
        yield h
        assert h.errors == []
    finally:
        context.close()


def test_mobile_slash_menu_all_assistants_commands_and_skills(phone):
    codex_skills = [skill_row("codex", f"skill-{i:02d}", scope="项目技能 · projA") for i in range(1, 36)]
    codex_skills.append(skill_row("codex", "skill-01", scope="个人技能"))
    claude_deploy = skill_row("claude", "deploy", scope="个人命令", description="上线到测试环境")
    claude_extra = skill_row("claude", "extra-skill", scope="项目技能 · projA", description="Claude 补充技能")
    ag_workflow = skill_row("antigravity", "ag-workflow", scope="技能", description="AG 工作流")

    def cmds(q):
        app = q.get("app")
        if app == "codex":
            return {"items": [
                cmd_row("compact", title="压缩上下文", detail="压缩"),
                cmd_row("plan", title="计划模式", detail="先出计划"),
                cmd_row("goal", title="长任务目标", detail="目标"),
                cmd_row("persistent", title="持续模式", detail="持续推进"),
            ]}
        if app == "claude":
            return {"items": [
                cmd_row("compact", title="压缩上下文", detail="压缩", input_hint="重点"),
                cmd_row("review", title="审查改动", detail="审查"),
                cmd_row("deploy", detail="上线到测试环境", scope="个人命令"),
            ]}
        if app == "deepseek":
            return {"items": [
                cmd_row("compact", title="压缩上下文", detail="压缩"),
                cmd_row("permission", title="切换权限", detail="切换权限"),
            ]}
        if app == "antigravity":
            return {"items": [
                cmd_row("plan", title="计划模式", detail="计划"),
                cmd_row("ag-workflow", title="AG 工作流", detail="工作流", scope="技能"),
            ]}
        return {"items": []}

    def refs(q):
        app = q.get("app")
        offset = int(q.get("offset", "0"))
        if q.get("kind") != "skill":
            return {"items": [], "has_more": False, "next_offset": 30, "total": 0}
        if app == "codex":
            return paginate(codex_skills, offset, "scan-cx")
        if app == "claude":
            return paginate([claude_deploy, claude_extra], offset, "scan-cl")
        if app == "antigravity":
            return paginate([ag_workflow], offset, "scan-ag")
        return {"items": [], "has_more": False, "next_offset": 30, "total": 0}

    phone.commands_handler = cmds
    phone.refs_handler = refs

    # 1) Codex mobile /: real commands + paginated $skills, NO desktop-only Teleply commands.
    phone.open_chat("codex", "cx-1")
    field = phone.page.locator("#cvText")
    field.click()
    field.fill("/")
    expect(phone.page.locator("#referenceSuggestions")).to_be_visible()
    expect(phone.page.locator("#referenceSuggestions .reference-tier").first).to_have_text("Codex 的命令和技能")
    list_text = phone.page.locator("#referenceSuggestions .reference-list").inner_text()
    for expected in ("/compact", "/plan", "/goal", "/persistent"):
        assert expected in list_text
    for desktop_only in ("/split", "/side", "/switch", "/linked"):
        assert desktop_only not in list_text

    field.fill("/skill-35")
    row = phone.page.locator("#referenceSuggestions .reference-row")
    expect(row).to_have_count(1)
    expect(row).to_contain_text("$skill-35")
    row.click()
    expect(field).to_have_value("")
    assert phone.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "skill-35"
    assert [int(c.get("offset", "0")) for c in phone.ref_calls if c.get("app") == "codex" and c.get("kind") == "skill"] == [0, 30]

    # 2) Claude mobile /: commands insert normally; skill attaches chip.
    phone.open_chat("claude", "cl-1")
    field.click()
    field.fill("/rev")
    expect(phone.page.locator("#referenceSuggestions .reference-row")).to_have_count(1)
    phone.page.locator("#referenceSuggestions .reference-row").first.click()
    expect(field).to_have_value("/review ")

    field.fill("/extra-sk")
    expect(phone.page.locator("#referenceSuggestions .reference-row")).to_have_count(1)
    phone.page.locator("#referenceSuggestions .reference-row").first.click()
    expect(field).to_have_value("")
    assert phone.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "extra-skill"

    # 3) DeepSeek mobile /: native command inserts cleanly.
    phone.open_chat("deepseek", "ds-1")
    field.click()
    field.fill("/perm")
    expect(phone.page.locator("#referenceSuggestions .reference-row")).to_have_count(1)
    phone.page.locator("#referenceSuggestions .reference-row").first.click()
    expect(field).to_have_value("/permission ")

    # 4) Antigravity mobile /: workflow skill attaches cleanly without stale cross-app items.
    phone.open_chat("antigravity", "ag-1")
    field.click()
    field.fill("/ag-work")
    expect(phone.page.locator("#referenceSuggestions .reference-row")).to_have_count(1)
    phone.page.locator("#referenceSuggestions .reference-row").first.click()
    expect(field).to_have_value("")
    assert phone.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "ag-workflow"


def test_mobile_codex_persistent_infinity_plan_cancel_and_managed(phone):
    phone.codex_states["cx-1"] = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
        "mobile_actions": {
            "commands": ["compact", "plan", "goal", "persistent"],
            "managed": True,
            "goal_known": True,
            "goal": None,
        },
    }
    phone.commands_handler = lambda q: {"items": [
        cmd_row("compact", title="压缩上下文"),
        cmd_row("plan", title="计划模式"),
        cmd_row("goal", title="长任务目标"),
        cmd_row("persistent", title="持续模式"),
    ]}
    phone.open_chat("codex", "cx-1")
    phone.page.wait_for_function("!document.getElementById('modeChoice').hidden")

    # Compact gear button aligned cleanly with + and model chip.
    expect(phone.page.locator("#modeChoice")).to_have_class(pytest.importorskip("re").compile(r"\bis-gear-only\b"))
    centers = phone.page.locator("#addImageBtn,#modelChoice,#modeChoice").evaluate_all(
        "ns => ns.map(n => { const r = n.getBoundingClientRect(); return r.y + r.height / 2; })"
    )
    assert max(centers) - min(centers) < 1

    # Model supports persistent + commands has persistent -> /goal & /persistent merged, NO second goal manager.
    phone.page.locator("#modeChoice").click()
    expect(phone.page.locator("#codexMobileSheet")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-section='goal']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='persistent']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='plan']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='managed']")).to_be_visible()
    phone.page.keyboard.press("Escape")

    # Model sheet shows ∞ Persistent near efforts and is mutually exclusive with other efforts.
    phone.page.locator("#modelChoice").click()
    expect(phone.page.locator("#modelSheet")).to_be_visible()
    inf_btn = phone.page.locator("#effortRows button[data-effort='persistent']")
    high_btn = phone.page.locator("#effortRows button", has_text="高")
    expect(inf_btn).to_contain_text("∞")
    inf_btn.click()
    expect(inf_btn).to_have_attribute("aria-checked", "true")
    expect(high_btn).to_have_attribute("aria-checked", "false")
    high_btn.click()
    expect(high_btn).to_have_attribute("aria-checked", "true")
    expect(inf_btn).to_have_attribute("aria-checked", "false")
    inf_btn.click()
    phone.page.locator("#applyModel").click()

    expect(phone.page.locator("#modelChoice")).to_contain_text("Astra · ∞")
    expect(phone.page.locator("#codexModePills [data-pill='persistent']")).to_be_visible()

    # Switching to Plan exits persistent and returns to Astra's legal default effort ("high").
    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='plan']").click()
    expect(phone.page.locator("#modelChoice")).to_contain_text("Astra · 高")
    expect(phone.page.locator("#codexModePills [data-pill='plan']")).to_be_visible()
    expect(phone.page.locator("#codexModePills [data-pill='persistent']")).to_have_count(0)
    expect(phone.page.locator("#modeChoice")).to_contain_text("计划")

    # Plan is cancellable without touching draft text.
    field = phone.page.locator("#cvText")
    field.fill("保留的草稿")
    phone.page.locator("#codexModePills [data-pill='plan'] button").click()
    expect(phone.page.locator("#codexModePills")).to_be_hidden()
    expect(field).to_have_value("保留的草稿")

    # Model without default_effort ("medium-only": efforts=["medium","persistent"]) exits persistent to legal "medium".
    phone.page.locator("#modelChoice").click()
    phone.page.locator("#modelRows button", has_text="Mid").click()
    phone.page.locator("#effortRows button[data-effort='persistent']").click()
    phone.page.locator("#applyModel").click()
    expect(phone.page.locator("#modelChoice")).to_contain_text("Mid · ∞")
    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='plan']").click()
    expect(phone.page.locator("#modelChoice")).to_contain_text("Mid · 中")
    phone.page.locator("#codexModePills [data-pill='plan'] button").click()

    # Slash /goal and /persistent are synonymous on persistent-capable models.
    field.click()
    field.fill("/goal")
    phone.page.locator("#referenceSuggestions .reference-row", has_text="/goal").click()
    expect(field).to_have_value("")
    expect(phone.page.locator("#modelChoice")).to_contain_text("Mid · ∞")
    assert not phone.codex_sends

    # Default send does NOT force managed=true; enabling managed sends managed=true & mode=default.
    phone.page.locator("#codexModePills [data-pill='persistent'] button").click()
    field.fill("普通发送测试")
    phone.page.locator("#cvBtn").click()
    phone.page.wait_for_function("!sending")
    assert len(phone.codex_sends) == 1
    assert not phone.codex_sends[0]["settings"].get("managed")

    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='managed']").click()
    expect(phone.page.locator("#codexModePills [data-pill='managed']")).to_be_visible()
    field.fill("后台执行任务")
    phone.page.locator("#cvBtn").click()
    phone.page.wait_for_function("!sending")
    assert len(phone.codex_sends) == 2
    assert phone.codex_sends[1]["settings"]["managed"] is True
    assert phone.codex_sends[1]["settings"]["mode"] == "default"

    # Existing Plan card confirm execution keeps original plan_id protocol (rendered from state.plan + message).
    phone.chat_messages["codex:cx-1"] = [{"id": "plan-42", "role": "assistant", "text": "1. 第一步\n2. 第二步", "time": 1767323055000}]
    phone.codex_states["cx-1"]["plan"] = {"id": "plan-confirmation", "source_id": "plan-42", "ready": True, "text": "1. 第一步\n2. 第二步"}
    phone.page.evaluate("() => loadConv(true)")
    field.fill("留给下一条的草稿")
    phone.page.evaluate("""() => {
      codexUI.addImported(cur, {id:'hold',name:'draft.png',thumbnail:'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='},{name:'draft.png',size:123});
      referencesUI.addChat(cur,{app:'codex',id:'cx-2',title:'参考',folder:'projB',updated:1});
    }""")
    phone.page.locator(".codex-card button", has_text="执行计划").click()
    phone.page.wait_for_function("!sending")
    assert phone.codex_sends[-1]["plan_id"] == "plan-confirmation"
    assert not phone.codex_sends[-1].get("attachments")
    assert not phone.codex_sends[-1].get("references")
    expect(field).to_have_value("留给下一条的草稿")
    assert phone.page.evaluate("codexUI.imageSnapshot(cur).length") == 1
    assert phone.page.evaluate("referencesUI.snapshot(cur).length") == 1
    phone.page.evaluate("() => {codexUI.clearImages(cur); referencesUI.clear(cur)}")
    assert phone.codex_sends[-1]["settings"]["mode"] == "default"
    phone.codex_states["cx-1"]["plan"] = None
    phone.chat_messages["codex:cx-1"] = []

    # /plan <task>, /persistent <task>, /goal <task> send as normal conversation turns (intent="start") with proper settings.
    for cmd_text, exp_mode, exp_effort in (
        ("/plan 规划发布步骤", "plan", "high"),
        ("/persistent 持续排查", "default", "persistent"),
        ("/goal 同义持续任务", "default", "persistent"),
    ):
        field.fill(cmd_text)
        phone.page.locator("#cvBtn").click()
        phone.page.wait_for_function("!sending")
        sent = phone.codex_sends[-1]
        assert sent["text"] == cmd_text
        assert sent["settings"]["mode"] == exp_mode
        assert sent["settings"]["effort"] == exp_effort
        assert not sent["settings"].get("managed")


def test_mobile_codex_goal_manager_non_persistent_model(phone):
    state = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "older", "effort": "medium", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
        "mobile_actions": {
            "commands": ["compact", "plan", "goal", "persistent"],
            "managed": False,
            "goal_known": True,
            "goal": {"objective": "完成移动端回归", "status": "active"},
        },
    }
    phone.codex_states["cx-1"] = state
    phone.open_chat("codex", "cx-1")
    phone.page.wait_for_function("!document.getElementById('modeChoice').hidden")

    # Put draft text and a reference chip in composer before goal commands.
    field = phone.page.locator("#cvText")
    field.fill("不要清掉我的草稿")
    phone.page.evaluate("referencesUI.addChat(cur, {app:'codex', id:'cx-2', title:'参考对话', folder:'projB', updated:1})")
    expect(phone.page.locator("#referenceChips .reference-chip")).to_have_count(1)

    # Active goal: shows pause & clear (not resume), NO persistent or managed.
    phone.page.locator("#modeChoice").click()
    expect(phone.page.locator("#codexMobileSheet [data-section='goal']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='persistent']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='managed']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet")).to_contain_text("完成移动端回归")
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-pause']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-clear']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-resume']")).to_have_count(0)

    # Pause goal: client unique request_id, no attachments/refs/settings, intent="command" -> toast, no bubble, draft intact!
    state["mobile_actions"]["goal"] = {"objective": "完成移动端回归", "status": "paused"}
    phone.page.locator("#codexMobileSheet [data-action='goal-pause']").click()
    phone.page.wait_for_function("() => document.querySelector('#codexMobileSheet [data-action=\"goal-resume\"]') !== null")
    req1 = phone.codex_sends[-1]
    assert req1["text"] == "/goal pause"
    assert req1["id"] == "cx-1"
    assert req1["intent"] == "auto"
    assert len(req1["request_id"]) == 32
    assert req1["attachments"] == []
    assert req1["references"] == []
    assert "settings" not in req1
    expect(field).to_have_value("不要清掉我的草稿")
    assert len(phone.page.evaluate("referencesUI.snapshot(cur)")) == 1
    assert not phone.page.evaluate("JSON.parse(localStorage.getItem('lbr_outbox_v1')||'[]').some(x => x.text === '/goal pause')")

    # Paused goal: resume now visible, pause hidden.
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-pause']")).to_have_count(0)
    state["mobile_actions"]["goal"] = {"objective": "完成移动端回归", "status": "active"}
    phone.page.locator("#codexMobileSheet [data-action='goal-resume']").click()
    phone.page.wait_for_function("() => document.querySelector('#codexMobileSheet [data-action=\"goal-pause\"]') !== null")
    req2 = phone.codex_sends[-1]
    assert req2["text"] == "/goal resume"
    assert req2["request_id"] != req1["request_id"]

    # While running: goal pause/resume/clear unavailable, status & goal submit disabled.
    state["running"] = True
    state["managed"] = True
    phone.page.evaluate("s => codexUI.applyState(cur, s)", state)
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-pause']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-clear']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-status']")).to_be_disabled()
    expect(phone.page.locator("#codexGoalSubmit")).to_be_disabled()
    expect(phone.page.locator("#codexStatusStrip")).to_contain_text("本轮正在后台执行")

    # goal_known=false when idle: no pause/resume/clear, /goal status works on demand.
    state["running"] = False
    state["managed"] = False
    state["mobile_actions"]["goal_known"] = False
    state["mobile_actions"]["goal"] = None
    phone.page.evaluate("s => codexUI.applyState(cur, s)", state)
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-pause']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='goal-clear']")).to_have_count(0)
    phone.page.locator("#codexMobileSheet [data-action='goal-status']").click()
    phone.page.wait_for_function("() => document.querySelector('#codexMobileSheet').textContent.includes('完成移动端回归')")
    assert phone.codex_sends[-1]["text"] == "/goal status"

    # Submitting a new goal task starts a normal conversation turn WITHOUT wiping main draft/refs!
    phone.page.locator("#codexGoalInput").fill("梳理新需求")
    phone.page.locator("#codexGoalSubmit").click()
    phone.page.wait_for_function("!sending")
    req_goal = phone.codex_sends[-1]
    assert req_goal["text"] == "/goal 梳理新需求"
    assert req_goal["settings"]["mode"] == "default"
    expect(field).to_have_value("不要清掉我的草稿")
    assert len(phone.page.evaluate("referencesUI.snapshot(cur)")) == 1


def test_mobile_codex_compact_confirm_ring_draft_protection_cross_chat_and_unconfirmed(phone):
    phone.chat_runtimes["codex:cx-1"] = {"context_state": "available", "percent": 82}
    phone.chat_runtimes["codex:cx-2"] = {"context_state": "available", "percent": 25}
    s1 = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
        "mobile_actions": {"commands": ["compact", "plan", "goal", "persistent"], "managed": True, "goal_known": True, "goal": None},
    }
    s2 = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
        "mobile_actions": {"commands": ["compact", "plan", "goal", "persistent"], "managed": True, "goal_known": True, "goal": None},
    }
    phone.codex_states["cx-1"] = s1
    phone.codex_states["cx-2"] = s2
    phone.open_chat("codex", "cx-1")
    phone.page.wait_for_function("!document.getElementById('ctxRing').hidden")
    expect(phone.page.locator("#ctxRing span")).to_have_text("82")

    # Stage draft text, image, reference, and plan mode setting.
    field = phone.page.locator("#cvText")
    field.fill("重要草稿文字")
    phone.page.evaluate("""() => {
      codexUI.addImported(cur, {id:'img-1', name:'shot.png', thumbnail:'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=='}, {name:'shot.png', size:123});
      referencesUI.addChat(cur, {app:'codex', id:'cx-2', title:'另一条对话', folder:'projB', updated:1});
    }""")
    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='plan']").click()
    expect(phone.page.locator("#codexModePills [data-pill='plan']")).to_be_visible()

    # Open compact, cancel confirmation -> zero sends, everything untouched.
    phone.page.locator("#modeChoice").click()
    expect(phone.page.locator("#codexMobileSheet [data-section='compact']")).to_contain_text("上下文已用约 82%")
    phone.page.locator("#codexMobileSheet [data-action='compact']").click()
    expect(phone.page.locator("#confirmSheet")).to_be_visible()
    phone.page.locator("#confirmSheet button", has_text="取消").click()
    assert phone.codex_sends == []

    # Confirm compact -> sends clean /compact command, preserves draft/image/ref/plan setting!
    def on_send(body):
        s1["compacting"] = True
        s1["running"] = True
        s1["active_turn_id"] = "turn-cmp-1"
        return {"ok": True, "accepted": True, "intent": "command", "command": "/compact", "text": "已请求原生压缩，等待完成。"}

    phone.codex_send_handler = on_send
    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='compact']").click()
    phone.page.locator("#confirmSheet button", has_text="确定").click()
    phone.page.wait_for_function("document.getElementById('ctxRing').classList.contains('is-compacting')")

    assert len(phone.codex_sends) == 1
    req = phone.codex_sends[0]
    assert req["id"] == "cx-1"
    assert req["text"] == "/compact"
    assert req["intent"] == "auto"
    assert len(req["request_id"]) == 32
    assert req["attachments"] == []
    assert req["references"] == []
    assert "settings" not in req
    expect(field).to_have_value("重要草稿文字")
    assert phone.page.evaluate("codexUI.imageSnapshot(cur).length") == 1
    assert len(phone.page.evaluate("referencesUI.snapshot(cur)")) == 1
    expect(phone.page.locator("#codexModePills [data-pill='plan']")).to_be_visible()
    assert not phone.page.evaluate("JSON.parse(localStorage.getItem('lbr_outbox_v1')||'[]').some(x => x.text === '/compact')")
    expect(phone.page.locator("#codexStatusStrip")).to_contain_text("正在压缩上下文")

    # Stop sends ONLY for this turn's turn_id.
    phone.page.locator('.cv-top button[aria-label="停止当前轮"]').click()
    phone.page.wait_for_function("() => document.getElementById('stopStatusBar') && !document.getElementById('stopStatusBar').hidden")
    assert len(phone.codex_stops) == 1
    assert phone.codex_stops[0]["id"] == "cx-1"
    assert phone.codex_stops[0]["turn_id"] == "turn-cmp-1"

    # Cross-chat isolation: switching to cx-2 clears spinning ring & status strip immediately.
    phone.open_chat("codex", "cx-2")
    phone.page.wait_for_function("document.querySelector('#ctxRing span')?.textContent === '25'")
    assert not phone.page.evaluate("document.getElementById('ctxRing').classList.contains('is-compacting')")
    expect(phone.page.locator("#codexStatusStrip")).to_be_hidden()

    # Return to cx-1 after compaction completes with native_notice -> ring updates, success shown.
    s1["compacting"] = False
    s1["running"] = False
    s1["active_turn_id"] = None
    s1["native_notice_id"] = "notice-ok-1"
    s1["native_notice"] = "上下文压缩完成"
    s1["native_failed"] = False
    phone.chat_runtimes["codex:cx-1"] = {"context_state": "available", "percent": 31}
    phone.open_chat("codex", "cx-1")
    phone.page.wait_for_function("document.querySelector('#ctxRing span')?.textContent === '31'")
    assert not phone.page.evaluate("document.getElementById('ctxRing').classList.contains('is-compacting')")
    expect(phone.page.locator("#codexStatusStrip")).to_contain_text("上下文压缩完成")

    # Unconfirmed network error -> NEVER auto-resends; manual check only calls GET receipt!
    phone.codex_send_handler = lambda body: (502, {"error": "gateway timeout"})
    phone.codex_receipt_handler = lambda q: (502, {"error": "still unreachable"})
    sends_before = len(phone.codex_sends)
    phone.page.locator("#modeChoice").click()
    phone.page.locator("#codexMobileSheet [data-action='compact']").click()
    phone.page.locator("#confirmSheet button", has_text="确定").click()
    expect(phone.page.locator("#codexStatusStrip")).to_contain_text("未确认")
    phone.page.wait_for_timeout(400)
    assert len(phone.codex_sends) == sends_before + 1

    receipts_before = len(phone.receipt_calls)
    phone.codex_receipt_handler = lambda q: {"state": "unknown"}
    phone.page.locator("#codexStatusStrip .codex-status-btn", has_text="核对状态").click()
    phone.page.wait_for_function("() => !document.getElementById('codexStatusStrip').textContent.includes('未确认')")
    assert len(phone.codex_sends) == sends_before + 1
    assert len(phone.receipt_calls) == receipts_before + 1
    expect(field).to_have_value("重要草稿文字")
    assert phone.page.evaluate("codexUI.imageSnapshot(cur).length") == 1
    assert len(phone.page.evaluate("referencesUI.snapshot(cur)")) == 1

    # Picking /compact from mobile / menu also requires confirmation and keeps image & reference drafts.
    phone.commands_handler = lambda q: {"items": [cmd_row("compact", title="压缩上下文")]}
    phone.codex_send_handler = lambda body: {"ok": True, "accepted": True, "intent": "command", "command": "/compact", "text": "已请求原生压缩，等待完成。"}
    field.click()
    field.fill("/comp")
    phone.page.locator("#referenceSuggestions .reference-row", has_text="/compact").click()
    expect(phone.page.locator("#confirmSheet")).to_be_visible()
    phone.page.locator("#confirmSheet button", has_text="确定").click()
    phone.page.wait_for_function("() => document.getElementById('codexStatusStrip').textContent.includes('已请求压缩') || document.getElementById('ctxRing').classList.contains('is-compacting')")
    assert phone.codex_sends[-1]["text"] == "/compact"
    assert phone.codex_sends[-1]["attachments"] == []
    assert phone.codex_sends[-1]["references"] == []
    assert phone.page.evaluate("codexUI.imageSnapshot(cur).length") == 1
    assert len(phone.page.evaluate("referencesUI.snapshot(cur)")) == 1

    # Failed/unconfirmed compaction notice via native_failed=true displays warning cleanly.
    s1["compacting"] = False
    s1["running"] = False
    s1["native_notice_id"] = "notice-fail-1"
    s1["native_notice"] = "压缩已结束，未确认成功"
    s1["native_failed"] = True
    phone.page.evaluate("s => codexUI.applyState(cur, s)", s1)
    expect(phone.page.locator("#codexStatusStrip")).to_contain_text("压缩已结束，未确认成功")
    expect(phone.page.locator("#codexStatusStrip")).to_have_class(pytest.importorskip("re").compile(r"\bis-warn\b"))


def test_mobile_old_pc_fallback_never_force_enables_or_sends_plain_text(phone):
    # Case A: old PC apptools without mobile_actions, no mode capability, empty composer/commands.
    phone.codex_states["cx-1"] = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort"], "stop": False, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
    }
    phone.commands_handler = lambda q: {"items": []}
    phone.open_chat("codex", "cx-1")
    phone.page.wait_for_timeout(150)
    expect(phone.page.locator("#modeChoice")).to_be_hidden()

    # Typing unsupported commands must NEVER fall back to plain chat text.
    field = phone.page.locator("#cvText")
    for cmd in ("/compact", "/plan 测试", "/goal status", "/goal 测试", "/persistent 测试"):
        field.fill(cmd)
        phone.page.locator("#cvBtn").click()
        phone.page.wait_for_timeout(80)
        expect(field).to_have_value(cmd)
    assert phone.codex_sends == []

    # Case B: old PC legacy route without mobile_actions (composer/commands returns only compact; mode supported via capabilities_now).
    phone.codex_states["cx-2"] = {
        "available": True,
        "route": "legacy",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
    }
    phone.commands_handler = lambda q: {"items": [cmd_row("compact", title="压缩上下文")]}
    phone.open_chat("codex", "cx-2")
    phone.page.wait_for_function("!document.getElementById('modeChoice').hidden")
    phone.page.locator("#modeChoice").click()
    expect(phone.page.locator("#codexMobileSheet [data-action='plan']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='compact']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='persistent']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-action='managed']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-section='goal']")).to_have_count(0)
    phone.page.keyboard.press("Escape")

    field.fill("/goal 尝试发送")
    phone.page.locator("#cvBtn").click()
    phone.page.wait_for_timeout(80)
    assert phone.codex_sends == []
    expect(field).to_have_value("/goal 尝试发送")

    # Case C: old Wave 101 PC (apptools, no mobile_actions, composer/commands has all 4) -> Plan/Persistent/Compact enabled, NO Managed.
    phone.codex_states["cx-1"] = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
    }
    phone.commands_handler = lambda q: {"items": [
        cmd_row("compact", title="压缩上下文"),
        cmd_row("plan", title="计划模式"),
        cmd_row("goal", title="长任务目标"),
        cmd_row("persistent", title="持续模式"),
    ]}
    # Fresh page load or cache expiry check on cx-1 (new conversation switch invalidates nothing in fetchedCommands if cached; force different id or clear).
    phone.open_chat("codex", "cx-3")
    phone.codex_states["cx-3"] = phone.codex_states["cx-1"]
    phone.page.evaluate("() => codexUI.refresh(cur, true)")
    phone.page.wait_for_function("!document.getElementById('modeChoice').hidden")
    phone.page.locator("#modeChoice").click()
    expect(phone.page.locator("#codexMobileSheet [data-action='plan']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='persistent']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='compact']")).to_be_visible()
    expect(phone.page.locator("#codexMobileSheet [data-action='managed']")).to_have_count(0)
    expect(phone.page.locator("#codexMobileSheet [data-section='goal']")).to_have_count(0)


def test_desktop_existing_commands_and_bindings_unchanged(desk):
    desk.codex_states["cx-1"] = {
        "available": True,
        "route": "apptools",
        "running": False,
        "status": "idle",
        "compacting": False,
        "settings": {"model": "astra", "effort": "high", "mode": "default"},
        "catalog": {"models": MODELS},
        "questions": [],
        "capabilities_now": {"settings": ["model", "effort", "mode"], "stop": True, "queue": True, "steer": True, "send_modes": ["send", "steer", "queue"]},
        "mobile_actions": {"commands": ["compact", "plan", "goal", "persistent"], "managed": True, "goal_known": True, "goal": None},
    }
    desk.commands_handler = lambda q: {"items": [cmd_row("compact", title="压缩上下文")]}
    desk.open_chat("codex", "cx-1")

    # Desktop slash menu keeps Teleply commands + Codex commands.
    field = desk.page.locator("#cvText")
    field.click()
    field.fill("/")
    expect(desk.page.locator("#referenceSuggestions .reference-tier")).to_have_text(["遥应", "Codex 的命令和技能"])
    for name in ("/side", "/quote", "/split", "/new", "/compact"):
        expect(desk.page.locator("#referenceSuggestions .reference-list")).to_contain_text(name)
    field.press("Escape")
    field.fill("")

    # Desktop #modeChoice keeps label & opens #modeSheet (4 radio choices), never #codexMobileSheet.
    expect(desk.page.locator("#modeChoice")).to_have_text("普通执行")
    desk.page.locator("#modeChoice").click()
    expect(desk.page.locator("#modeSheet")).to_be_visible()
    expect(desk.page.locator("#modeRows button")).to_have_count(4)
    expect(desk.page.locator("#codexMobileSheet")).to_be_hidden()
