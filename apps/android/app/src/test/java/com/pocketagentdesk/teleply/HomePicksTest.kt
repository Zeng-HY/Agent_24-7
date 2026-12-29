package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class HomePicksTest {
    private val apps = listOf("codex", "claude", "deepseek", "antigravity")

    @Test fun tapsNarrowThenExpandAndAllOrNoneClearTheFilter() {
        val all = SourceFilter(apps = apps)
        assertFalse(all.on)
        assertNull(all.single)
        val one = all.tap("codex")
        assertTrue(one.on)
        assertEquals("codex", one.single)
        assertEquals(listOf("codex"), apps.filter(one::allows))
        val two = one.tap("claude")
        assertTrue(two.on)
        assertNull(two.single)
        assertEquals(apps.take(2), apps.filter(two::allows))
        for (filter in listOf(two.tap("deepseek").tap("antigravity"), one.tap("codex"))) {
            assertFalse(filter.on)
            assertNull(filter.single)
            assertTrue(filter.lit.isEmpty())
            assertTrue(apps.all(filter::allows))
        }
    }

    @Test fun missingAssistantTemporarilyShowsEverything() {
        val missing = SourceFilter(apps = apps).tap("codex").copy(apps = apps.drop(1))
        assertFalse(missing.on)
        assertNull(missing.single)
        assertTrue(missing.apps.all(missing::allows))
        val back = missing.copy(apps = apps)
        assertEquals("codex", back.single)
        assertEquals(listOf("codex"), apps.filter(back::allows))
    }

    private fun thing(item: DeskItem, state: String = "", child: DeskItem? = null): HomeThing {
        val items = listOfNotNull(item, child)
        val row = DeskRow("thread:${item.key}", "one", item.title, false, 2, item.at, items.size, items)
        return HomeThing(row, items.map {
            HomeMember(it, DeskRecord(it.key, it.app, it.id, state = if (it == child) "waiting" else state))
        })
    }

    private val things = (1..12).map {
        thing(DeskItem("a:$it", "a", "Topic $it", at = it.toLong()), if (it == 2) "running" else "",
            if (it == 1) DeskItem("a:child", "a", "Question", at = 20, parent = "a:1") else null)
    } + listOf(
        thing(DeskItem("b:last", "b", "Latest", at = 13)),
        thing(DeskItem("a:sub", "a", "Child", at = 25, parent = "a:3")),
        thing(DeskItem("a:bot", "a", "Program", at = 30, by = "program")),
        thing(DeskItem("a:@new", "a", "Draft", at = 40))
    )
    private val newest = (12 downTo 3).map { "a:$it" }

    @Test fun recentMainConversationsFillTenAfterFiltering() {
        assertEquals(listOf("b:last") + newest.take(9), homeRecents(things).map { it.top.item.key })
        assertEquals(newest, homeRecents(things) { it == "a" }.map { it.top.item.key })
    }

    @Test fun creationThenWaitingChildThenRunningThenNewestWithoutRepeats() {
        val job = NewJob("draft", "a", "", true, "", "start", body = "{}", pending = """{"state":"creating"}""")
        val first = listOf(job.preview, "a:child", "a:2")
        val suggestions = homeSuggestions(things, listOf(job))
        assertEquals(first, suggestions.map { it.id })
        assertEquals("a:child", (suggestions[1] as HomeSuggestion.Topic).member.item.key)
        val ids = homeSuggestions(things, listOf(job), limit = 30).map { it.id }
        assertEquals(first + "b:last" + newest, ids)
        assertEquals(ids.size, ids.distinct().size)
    }

    @Test fun waitingProgramAndDraftDoNotBecomeSuggestions() {
        val excluded = listOf(thing(DeskItem("a:bot", "a", "Program", at = 30, by = "program"), "waiting"),
            thing(DeskItem("a:@new", "a", "Draft", at = 40), "waiting"))
        assertTrue(homeSuggestions(excluded, emptyList()).isEmpty())
    }

    @Test fun othersAreWhatWaitsThenWhatIsUnreadAndNeverTheOpenOne() {
        fun unread(key: String, at: Long) = DeskItem(key, key.substringBefore(':'), key, at = at).let { item ->
            HomeThing(DeskRow("thread:$key", "one", key, false, 2, at, 1, listOf(item)),
                listOf(HomeMember(item, DeskRecord(key, item.app, item.id, state = "done", ended = at, seen = false))))
        }
        val all = things + unread("a:new1", 50) + unread("b:new2", 60)
        assertEquals(DeskWords.New, all.last().top.kind)
        fun ids(open: String?, limit: Int = 3) = homeOthers(all, open, limit).map { it.id }
        // The waiting one is a child: its own row opens it. What only runs, or was read, is not listed.
        assertEquals(listOf("a:child", "b:new2", "a:new1"), ids("a:5"))
        assertEquals(listOf("a:child", "b:new2"), ids("a:5", limit = 2))
        // With its main conversation open it stands in that one's own list; open itself, it is nowhere.
        assertEquals(listOf("b:new2", "a:new1"), ids("a:1"))
        assertEquals(listOf("b:new2", "a:new1"), ids("a:child"))
        assertEquals(listOf("a:child", "a:new1"), ids("b:new2"))
    }
}
