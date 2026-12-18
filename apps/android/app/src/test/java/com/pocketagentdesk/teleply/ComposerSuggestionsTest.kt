package com.pocketagentdesk.teleply

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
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
        val rows = listOf(JSONObject().put("name","security-review").put("title","安全审查"),
            JSONObject().put("name","review").put("title","审查改动"), JSONObject().put("name","init").put("detail","写一份 review 说明"))
        assertEquals(listOf("review","security-review","init"), composerMatches(rows,"rev").map { it.string("name") })
        assertEquals(3, composerMatches(rows,"REV").size)
        assertEquals(3, composerMatches(rows,"").size)
        assertTrue(composerMatches(rows,"压缩").isEmpty())
    }

    @Test fun pickedCommandFillsTheBox() {
        val compact = JSONObject().put("name","compact").put("text","/compact").put("input","")
        val goal = JSONObject().put("name","goal").put("text","/goal").put("input","[<objective>|clear]")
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
        assertEquals("/plan " to 6, pickCommand("/pl", plan, JSONObject().put("name","plan").put("input","要计划的事")))
    }

    @Test fun skillAfterEmojiUsesCharacterPositions() {
        val text = "🧑‍💻 \$re 看看"
        val trigger = composerTrigger(text, 5)!!
        assertEquals(ComposerTrigger(TriggerKind.Skill, "re", 2, 5), trigger)
        assertEquals("🧑‍💻 看看" to 2, dropTrigger(text, trigger))
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun listsAreReadForTheConversationInUse() = runTest {
        val workspace = WorkspaceController(backgroundScope, TestStore())
        workspace.bind(ChatKey("scope-1","d","demo"), FixtureApi(), true)
        runCurrent()
        workspace.suggest(composerTrigger("/",1))
        runCurrent()
        assertEquals(listOf("/compact","/plan","/goal","/persistent"), workspace.suggestions.value.commands?.map { it.string("text") })
        workspace.suggest(composerTrigger("\$固定",3))
        runCurrent()
        assertEquals("固定引用", workspace.suggestions.value.skills?.first()?.string("name"))
        assertEquals("固定", workspace.suggestions.value.skillQuery)
    }
}
