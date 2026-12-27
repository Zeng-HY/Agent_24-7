package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ComposerSuggestionsTest {
    @Test fun slashOnlyOpensTheMessageAndDollarAnyWord() {
        assertEquals(ComposerTrigger(TriggerKind.Command, "", 0, 1), composerTrigger("/", 1))
        assertEquals(ComposerTrigger(TriggerKind.Command, "com", 2, 6), composerTrigger("  /com", 6))
        assertEquals(ComposerTrigger(TriggerKind.Command, "com", 0, 8), composerTrigger("/compact", 4))
        assertNull(composerTrigger("看一下 /compact", 12))
        assertNull(composerTrigger("/compact ", 9))
        assertNull(composerTrigger("路径 a/b", 6))
        assertEquals(ComposerTrigger(TriggerKind.Skill, "rev", 2, 6), composerTrigger("用 \$rev", 6))
        assertEquals(TriggerKind.Skill, composerTrigger("$", 1)?.kind)
        assertNull(composerTrigger("价格 5$", 5))
        assertNull(composerTrigger("", 0))
        assertNull(composerTrigger("/x", 9))
    }

    @Test fun namesThatStartWithTheWordsComeFirst() {
        val rows = listOf(
            ComposerCommand("security-review", "/security-review", "安全审查"),
            ComposerCommand("review", "/review", "审查改动"),
            ComposerCommand("init", "/init", "初始化", "写一份 review 说明"),
        )
        assertEquals(listOf("review", "security-review", "init"), composerMatches(rows, "rev").map { it.name })
        assertEquals(3, composerMatches(rows, "REV").size)
        assertEquals(rows, composerMatches(rows, ""))
        assertEquals("review", composerMatches(rows, "改动").single().name)
        assertTrue(composerMatches(rows, "压缩").isEmpty())
    }

    @Test fun pickedCommandFillsTheBox() {
        val compact = ComposerCommand("compact", "/compact", "压缩")
        val goal = ComposerCommand("goal", "/goal", "目标", input = "[<objective>|clear]")
        assertEquals("/compact" to 8, pickCommand("/co", composerTrigger("/co",3)!!, compact))
        for (text in listOf("/go","/go 写完")) {
            assertEquals(("/goal " + text.substringAfter(' ',"")) to 6, pickCommand(text, composerTrigger(text,3)!!, goal))
        }
    }

    @Test fun pickedSkillLeavesTheBox() {
        assertEquals("请 看看" to 2, dropTrigger("请 \$rev 看看", composerTrigger("请 \$rev 看看",6)!!))
        assertEquals("" to 0, dropTrigger("\$re", composerTrigger("\$re",3)!!))
    }

    @Test fun slashAfterWordsIsIgnored() {
        assertNull(composerTrigger("你好 /pl", 6))
    }

    @Test fun planAndSkillTriggers() {
        val plan = composerTrigger("/pl",3)!!
        assertEquals(TriggerKind.Command, plan.kind)
        assertEquals("pl", plan.query)
        assertEquals(TriggerKind.Skill, composerTrigger("看 \$sk",4)?.kind)
        assertEquals("/plan " to 6, pickCommand("/pl", plan, ComposerCommand("plan", "", "计划", input = "要计划的事")))
    }

    @Test fun skillAfterEmojiUsesCharacterPositions() {
        val text = "🧑‍💻 \$re 看看"
        val trigger = composerTrigger(text, 5)!!
        assertEquals(ComposerTrigger(TriggerKind.Skill, "re", 2, 5), trigger)
        assertEquals("🧑‍💻 看看" to 2, dropTrigger(text, trigger))
    }

    @Test fun cursorInsideTokenPreservesTheRestOfTheDraft() {
        val text = "  /review 后面的字"
        val trigger = composerTrigger(text, 5)!!
        assertEquals("  /plan 后面的字" to 8, pickCommand(text, trigger, ComposerCommand("plan", "/plan", "计划", input = "任务")))
        val draft = "🚀 \$review 看看"
        val offsets = characterOffsets(draft)
        val skill = composerTrigger(draft, offsets.binarySearch(draft.indexOf("v")), offsets)!!
        assertEquals("🚀 看看" to 2, dropTrigger(draft, skill))
        assertEquals(3, characterOffsets("🚀 看看")[2])
        assertNull(composerTrigger(draft, offsets.binarySearch(1), offsets))
    }

    @Test fun malformedAndOverlongQueriesStayClosed() {
        assertNull(composerTrigger("//", 2))
        assertNull(composerTrigger("\$a/b", 4))
        assertNull(composerTrigger("\$a\$b", 4))
        assertNotNull(composerTrigger("/" + "x".repeat(64), 65))
        assertNull(composerTrigger("/" + "x".repeat(65), 66))
    }

    @Test fun onlyTheCurrentConversationCanUseResults() {
        val owner = ChatKey("scope", "device", "chat")
        val state = ReaderState(scope = owner.scope, device = Computer("device", "电脑", true), chat = Chat("chat", "对话"))
        assertTrue(state.ownsComposer(owner))
        assertFalse(state.ownsComposer(owner.copy(scope = "other")))
        assertFalse(state.ownsComposer(owner.copy(device = "other")))
        assertFalse(state.ownsComposer(owner.copy(chat = "other")))
        assertFalse(state.ownsComposer(owner.copy(app = "claude")))
        assertFalse(state.copy(expired = true).ownsComposer(owner))
        assertFalse(state.copy(chat = Chat("@new", "")).ownsComposer(owner.copy(chat = "@new")))
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun listsAreReadForTheConversationInUse() = runTest {
        val workspace = WorkspaceController(backgroundScope, TestStore())
        val owner = ChatKey("scope-1", "d", "demo")
        val api = FixtureApi()
        workspace.bind(owner, api, true)
        runCurrent()
        workspace.loadCommands()
        runCurrent()
        assertEquals(listOf("/compact", "/plan", "/goal", "/persistent"), workspace.state.value.commands.map { it.text })
        val skill = skillSuggestions(owner, "固定", "") { route, params ->
            assertEquals("composer/references", route)
            assertEquals(mapOf("app" to "codex", "id" to "demo", "query" to "固定", "kind" to "skill",
                "folder" to "", "projectless" to "1", "fresh" to "0", "offset" to "0", "scan_id" to ""), params)
            api.detail(owner.device, route, params)
        }.single()
        assertEquals("固定引用", skill.string("name"))
        repeat(2) { workspace.addReference(skill) }
        runCurrent()
        val reference = workspace.sendExtras().rows("references") { it }.single()
        assertEquals("fixture-reference", reference.string("id"))
        assertEquals("skill", reference.string("kind"))
        workspace.bind(owner.copy(chat = "other"), api, true)
        runCurrent()
        assertTrue(workspace.sendExtras().rows("references") { it }.isEmpty())
    }

    @Test fun skillIdentityAndComputerSearchResultsArePreserved() = runTest {
        val owner = ChatKey("scope", "device", "chat", "claude")
        val skill = JSONObject().put("kind", "skill").put("app", "claude").put("id", "1")
            .put("name", "clear-chinese").put("version", "123")
        val rows = skillSuggestions(owner, "中文", "project") { _, query ->
            assertEquals("project", query["folder"])
            assertEquals("0", query["projectless"])
            assertEquals(owner.app, query["app"])
            JSONObject().put("items", JSONArray().put(skill)
                .put(JSONObject(skill.toString()).put("app", "codex"))
                .put(JSONObject(skill.toString()).put("kind", "chat"))
                .put(JSONObject(skill.toString()).put("id", "")))
        }
        assertSame(skill, rows.single())
    }
}
