"""Offline browser tests for Wave 101 four-assistant slash menu & skill catalog."""
from __future__ import annotations

from urllib.parse import parse_qs, urlsplit

import pytest
from playwright.sync_api import expect

import remote
from agents import registry as agent_registry
from motion_check import ORIGIN, handle
from test_reading_tools import edge  # noqa: F401
from test_web_antigravity import render_page, serve_static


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


class CatalogHarness:
    def __init__(self, page):
        self.page = page
        self.errors: list[str] = []
        self.command_calls: list[dict] = []
        self.ref_calls: list[dict] = []
        self.new_ref_calls: list[dict] = []

        self.commands_handler = lambda q: {"items": []}
        self.refs_handler = lambda q: {"items": [], "has_more": False, "next_offset": 30, "total": 0}
        self.new_refs_handler = lambda q: {"items": [], "has_more": False, "next_offset": 30, "total": 0}
        self.folders = [
            {"path": "D:\\Synth\\projA", "name": "projA", "sources": ["Codex 项目", "Claude 项目"]},
            {"path": "D:\\Synth\\projB", "name": "projB", "sources": ["Codex 项目", "Claude 项目"]},
        ]

        page.on("pageerror", lambda err: self.errors.append(str(err)))
        page.add_init_script("""
          window.__capturedSlashSource = null;
          const wrapRefs = () => {
            if (!window.referencesUI || window.referencesUI.__wrappedSetSlash) return;
            window.referencesUI.__wrappedSetSlash = true;
            const orig = window.referencesUI.setSlashSource;
            window.referencesUI.setSlashSource = fn => {
              window.__capturedSlashSource = fn;
              return orig(fn);
            };
          };
          addEventListener('teleply-references-ready', wrapRefs, {capture: true});
        """)
        page.route("**/*", self._route)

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
            return route.fulfill(json={
                "app": app, "id": cid, "title": f"{app}:{cid}", "folder": cwd.rsplit("\\", 1)[-1],
                "cwd": cwd, "status": "idle", "messages": [], "has_more": False, "has_newer": False,
            })
        if path == "/api/chat/folders":
            return route.fulfill(json={"items": self.folders, "folders": [f["path"] for f in self.folders]})
        if path == "/api/chat/new/options" or path.endswith("/options"):
            return route.fulfill(json={"models": [{"id": "m1", "label": "测试模型", "efforts": []}], "note": ""})
        if path == "/api/chat/new/draft":
            return route.fulfill(json={"request_id": "a" * 32})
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
        if path == "/api/chat/new/references":
            self.new_ref_calls.append(q)
            res = self.new_refs_handler(q)
            if isinstance(res, tuple):
                return route.fulfill(status=res[0], json=res[1])
            return route.fulfill(json=res)
        if not path.startswith("/api/") and serve_static(route, path):
            return
        return handle(route, request)

    def open_console(self):
        self.page.set_viewport_size({"width": 1280, "height": 800})
        self.page.goto(ORIGIN + "/?console=1")
        self.page.wait_for_function("!!window.consoleUI && !!window.newChatUI && !!window.__capturedSlashSource")

    def open_chat(self, app: str, cid: str, cwd: str = "D:\\Synth\\projA"):
        self.page.evaluate(
            "c => openConv(c)",
            {"app": app, "id": cid, "title": f"{app}:{cid}", "folder": cwd.rsplit("\\", 1)[-1], "cwd": cwd},
        )
        self.page.locator("#cvText").wait_for()

    def catalog(self, selector: str = "#cvText") -> list[dict]:
        return self.page.evaluate("sel => window.__capturedSlashSource(document.querySelector(sel))", selector)

    def show_slash(self, text: str, selector: str = "#cvText"):
        field = self.page.locator(selector)
        field.click()
        field.fill(text)
        self.page.locator("#referenceSuggestions .reference-row").first.wait_for()
        return field


@pytest.fixture
def harness(edge):  # noqa: F811
    context = edge.new_context(viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    page = context.new_page()
    h = CatalogHarness(page)
    try:
        h.open_console()
        yield h
        assert h.errors == []
    finally:
        context.close()


def test_codex_existing_chat_parallel_empty_commands_paginates_and_uses_dollar_syntax(harness):
    skills = [skill_row("codex", f"skill-{i:02d}", scope="项目技能 · projA") for i in range(1, 36)]
    # Add a duplicate entry on page 2 to verify deduplication.
    skills.append(skill_row("codex", "skill-01", scope="个人技能"))

    harness.commands_handler = lambda q: {"items": []}
    harness.refs_handler = lambda q: paginate(skills, int(q.get("offset", "0")), "scan-cx-1")

    harness.open_chat("codex", "cx-1", "D:\\Synth\\projA")
    field = harness.show_slash("/skill-35")

    # Both commands and paginated kind=skill references were fetched.
    assert any(c.get("app") == "codex" and c.get("id") == "cx-1" for c in harness.command_calls)
    skill_offsets = [int(c.get("offset", "0")) for c in harness.ref_calls if c.get("kind") == "skill"]
    assert skill_offsets == [0, 30]
    assert harness.ref_calls[1].get("scan_id") == "scan-cx-1"

    # Row displays $skill-35 and Enter attaches the validated skill to this draft.
    row = harness.page.locator("#referenceSuggestions .reference-row")
    expect(row).to_have_count(1)
    expect(row).to_contain_text("$skill-35")
    field.press("Enter")
    expect(field).to_have_value("")
    assert harness.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "skill-35"

    # Exact catalog payload: 35 unique skills, no fabricated built-in commands, skillRef preserved.
    items = harness.catalog("#cvText")
    assert len(items) == 35
    assert [v["name"] for v in items].count("skill-01") == 1
    assert not any(v["text"] in ("/compact", "/plan", "/goal", "/persistent") for v in items)
    hit = next(v for v in items if v["name"] == "skill-35")
    assert hit["text"] == "$skill-35"
    assert hit["skillRef"] == skills[34]


def test_codex_existing_chat_preserves_backend_commands_alongside_dollar_skills(harness):
    backend_cmds = [
        cmd_row("compact", title="压缩上下文", detail="把较早的对话压成摘要"),
        cmd_row("plan", title="计划模式", detail="先出计划", input_hint="要计划的事"),
        cmd_row("goal", title="长任务目标", detail="设定目标", input_hint="目标"),
        cmd_row("persistent", title="持续执行", detail="持续推进直到完成"),
    ]
    codex_skills = [
        skill_row("codex", "plan", scope="个人技能", description="同名技能也保留为 $plan"),
        skill_row("codex", "write-clear-chinese", scope="个人技能", description="清晰自然中文写作"),
    ]
    harness.commands_handler = lambda q: {"items": backend_cmds}
    harness.refs_handler = lambda q: paginate(codex_skills, int(q.get("offset", "0")), "scan-cx-2")

    harness.open_chat("codex", "cx-2", "D:\\Synth\\projB")
    items = harness.catalog("#cvText")
    assert [v["text"] for v in items] == [
        "/compact", "/plan", "/goal", "/persistent", "$plan", "$write-clear-chinese",
    ]
    assert "skillRef" not in items[1]
    assert items[4]["skillRef"] == codex_skills[0]
    assert items[5]["skillRef"] == codex_skills[1]

    field = harness.show_slash("/write-clear")
    field.press("Enter")
    expect(field).to_have_value("")
    assert harness.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "write-clear-chinese"

    field = harness.show_slash("/pers")
    field.press("Enter")
    expect(field).to_have_value("/persistent ")


def test_claude_deepseek_antigravity_existing_chats_preserve_commands_and_dedupe(harness):
    claude_deploy = skill_row("claude", "deploy", scope="个人命令", description="上线到测试环境")
    claude_compact = skill_row("claude", "compact", scope="个人技能", description="重名不应覆盖内置")
    claude_extra = skill_row("claude", "extra-skill", scope="项目技能 · projA", description="仅在 references 中")
    ag_workflow = skill_row("antigravity", "ag-workflow", scope="技能", description="工作流")
    ag_extra = skill_row("antigravity", "ag-extra", scope="个人技能", description="补充技能")

    def cmds(q):
        app = q.get("app")
        if app == "claude":
            return {"items": [
                cmd_row("compact", title="压缩上下文", detail="压缩", input_hint="要保留的重点"),
                cmd_row("init", title="生成 CLAUDE.md", detail="说明"),
                cmd_row("review", title="审查改动", detail="审查"),
                cmd_row("security-review", title="安全审查", detail="安全"),
                cmd_row("plan", title="计划模式", detail="计划", input_hint="要计划的事"),
                cmd_row("goal", title="长任务目标", detail="目标", input_hint="目标"),
                cmd_row("deploy", detail="上线到测试环境", scope="个人命令"),
            ]}
        if app == "deepseek":
            return {"items": [
                cmd_row("compact", title="压缩上下文", detail="压缩"),
                cmd_row("goal", title="长任务目标", detail="目标"),
                cmd_row("plan", title="计划模式", detail="计划"),
                cmd_row("permission", title="切换权限", detail="权限"),
                cmd_row("feedback", title="反馈", detail="反馈"),
            ]}
        if app == "antigravity":
            return {"items": [
                cmd_row("plan", title="计划模式", detail="计划", input_hint="要做的事"),
                cmd_row("goal", title="长任务目标", detail="目标", input_hint="要做的事"),
                cmd_row("compact", title="压缩上下文", detail="压缩"),
                cmd_row("ag-workflow", title="AG 工作流", detail="工作流", scope="技能"),
            ]}
        return {"items": []}

    def refs(q):
        app = q.get("app")
        if app == "claude":
            return paginate([claude_deploy, claude_compact, claude_extra], int(q.get("offset", "0")), "scan-cl")
        if app == "antigravity":
            return paginate([ag_workflow, ag_extra], int(q.get("offset", "0")), "scan-ag")
        return {"items": [], "has_more": False, "next_offset": 30, "total": 0}

    harness.commands_handler = cmds
    harness.refs_handler = refs

    # 1) Claude: built-ins preserved, /deploy deduplicated with skillRef, /extra-skill appended with / syntax.
    harness.open_chat("claude", "cl-1")
    cl_items = harness.catalog("#cvText")
    assert [v["text"] for v in cl_items] == [
        "/compact", "/init", "/review", "/security-review", "/plan", "/goal", "/deploy", "/extra-skill",
    ]
    assert "skillRef" not in cl_items[0]
    assert cl_items[6]["skillRef"] == claude_deploy
    assert cl_items[7]["skillRef"] == claude_extra
    field = harness.show_slash("/extra-sk")
    field.press("Enter")
    expect(field).to_have_value("")
    assert harness.page.evaluate("referencesUI.snapshot(cur).at(-1).name") == "extra-skill"

    # 2) DeepSeek: existing commands preserved, no skills fabricated.
    harness.open_chat("deepseek", "ds-1")
    ds_items = harness.catalog("#cvText")
    assert [v["text"] for v in ds_items] == ["/compact", "/goal", "/plan", "/permission", "/feedback"]
    field = harness.show_slash("/perm")
    field.press("Enter")
    expect(field).to_have_value("/permission ")

    # 3) Antigravity: built-ins & workflow preserved, deduplicated with skillRef.
    harness.open_chat("antigravity", "ag-1")
    ag_items = harness.catalog("#cvText")
    assert [v["text"] for v in ag_items] == ["/plan", "/goal", "/compact", "/ag-workflow", "/ag-extra"]
    assert "skillRef" not in ag_items[0]
    assert ag_items[3]["skillRef"] == ag_workflow
    assert ag_items[4]["skillRef"] == ag_extra


def test_new_chat_real_cwd_pagination_and_invalidation_across_folders_and_agents(harness):
    proj_a_codex = [skill_row("codex", f"alpha-{i:02d}", scope="项目技能 · projA") for i in range(1, 34)]
    proj_b_codex = [skill_row("codex", "beta-only", scope="项目技能 · projB")]
    personal_codex = [skill_row("codex", "personal-only", scope="个人技能")]
    proj_a_claude = [skill_row("claude", "claude-alpha", scope="项目技能 · projA")]
    proj_a_ag = [skill_row("antigravity", "ag-alpha", scope="项目技能 · projA")]

    def new_refs(q):
        app = q.get("app")
        folder = q.get("folder", "")
        projectless = q.get("projectless", "")
        offset = int(q.get("offset", "0"))
        if app == "codex":
            if projectless == "1":
                return paginate(personal_codex, offset, "scan-new-pl")
            if folder.endswith("projA"):
                return paginate(proj_a_codex, offset, "scan-new-a")
            if folder.endswith("projB"):
                return paginate(proj_b_codex, offset, "scan-new-b")
        if app == "claude" and folder.endswith("projA"):
            return paginate(proj_a_claude, offset, "scan-new-cl-a")
        if app == "antigravity" and folder.endswith("projA"):
            return paginate(proj_a_ag, offset, "scan-new-ag-a")
        return {"items": [], "has_more": False, "next_offset": 30, "total": 0}

    harness.new_refs_handler = new_refs

    # Open New Chat stage on Codex in projA.
    harness.page.evaluate("() => newChatUI.open({app: 'codex', folder: 'D:\\\\Synth\\\\projA', name: 'projA'})")
    harness.page.locator("#newText").wait_for()
    assert harness.page.evaluate("() => [newChatUI.currentFolder(), newChatUI.isProjectless()]") == [
        "D:\\Synth\\projA", False,
    ]

    # Paginates beyond 30 items and inserts $alpha-33 in #newText; no fake commands.
    field = harness.show_slash("/alpha-33", "#newText")
    expect(harness.page.locator("#referenceSuggestions .reference-row")).to_contain_text("$alpha-33")
    field.press("Enter")
    expect(field).to_have_value("$alpha-33 ")

    items_a = harness.catalog("#newText")
    assert len(items_a) == 33
    assert items_a[32]["text"] == "$alpha-33"
    assert items_a[32]["skillRef"] == proj_a_codex[32]
    assert not any(v["text"].startswith("/") for v in items_a)
    assert harness.command_calls == [{"app":"codex","new":"1"}]

    # Switch folder to projB -> cache invalidates immediately.
    harness.page.evaluate("() => newChatUI.open({app: 'codex', folder: 'D:\\\\Synth\\\\projB', name: 'projB'})")
    assert harness.page.evaluate("() => newChatUI.currentFolder()") == "D:\\Synth\\projB"
    items_b = harness.catalog("#newText")
    assert [v["text"] for v in items_b] == ["$beta-only"]
    assert items_b[0]["skillRef"] == proj_b_codex[0]

    # Switch to projectless -> sends projectless=1 and folder="", invalidates projB cache.
    harness.page.evaluate("() => newChatUI.open({app: 'codex', projectless: true})")
    assert harness.page.evaluate("() => [newChatUI.currentFolder(), newChatUI.isProjectless()]") == ["", True]
    items_pl = harness.catalog("#newText")
    assert [v["text"] for v in items_pl] == ["$personal-only"]
    assert harness.new_ref_calls[-1]["projectless"] == "1"
    assert harness.new_ref_calls[-1]["folder"] == ""

    # Switch back to projA -> must re-fetch (stale projA entry was invalidated on switch).
    before_back = len(harness.new_ref_calls)
    harness.page.evaluate("() => newChatUI.open({app: 'codex', folder: 'D:\\\\Synth\\\\projA', projectless: false, name: 'projA'})")
    items_a_again = harness.catalog("#newText")
    assert len(items_a_again) == 33
    assert len(harness.new_ref_calls) == before_back + 2

    # Switch folder via the actual UI folder picker (#newFolderChoice -> projB) -> cache invalidates.
    harness.page.locator("#newFolderChoice").click()
    harness.page.locator("#newPickerResults .new-pick-row", has_text="projB").click()
    assert harness.page.evaluate("() => [newChatUI.currentFolder(), newChatUI.isProjectless()]") == [
        "D:\\Synth\\projB", False,
    ]
    assert [v["text"] for v in harness.catalog("#newText")] == ["$beta-only"]

    # Switch back to projA via picker for cross-assistant checks.
    harness.page.locator("#newFolderChoice").click()
    harness.page.locator("#newPickerResults .new-pick-row", has_text="projA").click()

    # Switch assistant to Claude in projA -> invalidates Codex cache, keeps valid Claude new-chat commands (not /compact) + real skill.
    harness.page.evaluate("() => newChatUI.selectApp('claude')")
    items_cl = harness.catalog("#newText")
    assert [v["text"] for v in items_cl] == ["/init", "/review", "/plan", "/goal", "/claude-alpha"]
    assert items_cl[-1]["skillRef"] == proj_a_claude[0]

    # Switch assistant to DeepSeek -> no fake commands.
    harness.page.evaluate("() => newChatUI.selectApp('deepseek')")
    assert harness.catalog("#newText") == []

    # Switch assistant to Antigravity in projA -> real skill uses /name, no fake commands.
    harness.page.evaluate("() => newChatUI.open({app: 'antigravity', folder: 'D:\\\\Synth\\\\projA', projectless: false, name: 'projA'})")
    items_ag = harness.catalog("#newText")
    assert [v["text"] for v in items_ag] == ["/ag-alpha"]
    assert items_ag[0]["skillRef"] == proj_a_ag[0]


def test_graceful_degradation_page_reset_non_skill_filtering_and_chat_invalidation(harness):
    # 1) Commands endpoint fails with 500 -> skills still load; non-skill rows are filtered out; page_reset recovers cleanly.
    page1_old = [skill_row("codex", f"old-{i:02d}") for i in range(1, 32)]
    page1_new = [skill_row("codex", f"fresh-{i:02d}") for i in range(1, 31)]
    page2_new = [
        skill_row("codex", "fresh-31"),
        {"kind": "chat", "id": "chat-leak", "title": "不应混入的对话"},
        {"kind": "skill", "id": "empty-name", "name": "   "},
    ]
    calls = {"n": 0}

    def flaky_refs(q):
        calls["n"] += 1
        offset = int(q.get("offset", "0"))
        scan_id = q.get("scan_id", "")
        if q.get("id") == "cx-2":
            return paginate([skill_row("codex", "chat-two-skill")], offset, "scan-c2")
        if offset == 0:
            return paginate(page1_old, 0, "scan-old")
        if offset == 30 and scan_id == "scan-old":
            return {
                "items": page1_new,
                "has_more": True,
                "next_offset": 30,
                "total": 31,
                "scan_id": "scan-new",
                "page_reset": True,
            }
        return {
            "items": page2_new,
            "has_more": False,
            "next_offset": 60,
            "total": 31,
            "scan_id": "scan-new",
        }

    harness.commands_handler = lambda q: (500, {"error": "temporary"})
    harness.refs_handler = flaky_refs

    harness.open_chat("codex", "cx-1", "D:\\Synth\\projA")
    items = harness.catalog("#cvText")
    assert len(items) == 31
    assert items[0]["text"] == "$fresh-01"
    assert items[-1]["text"] == "$fresh-31"
    assert not any(v["name"] == "old-01" for v in items)

    # 2) Switching existing conversation cx-1 -> cx-2 -> cx-1 invalidates cache properly.
    harness.commands_handler = lambda q: {"items": []}
    harness.open_chat("codex", "cx-2", "D:\\Synth\\projB")
    items_c2 = harness.catalog("#cvText")
    assert [v["text"] for v in items_c2] == ["$chat-two-skill"]

    before_return = len(harness.ref_calls)
    harness.open_chat("codex", "cx-1", "D:\\Synth\\projA")
    items_c1_again = harness.catalog("#cvText")
    assert len(items_c1_again) == 31
    assert len(harness.ref_calls) > before_return
