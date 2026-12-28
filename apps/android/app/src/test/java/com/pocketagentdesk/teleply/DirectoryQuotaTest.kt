package com.pocketagentdesk.teleply

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DirectoryQuotaTest {
    @Test fun aRemoteSearchKeepsIdentityAndNeverRevealsAnotherQueryOrHiddenRows() {
        val reply = JSONObject("""{"q":"Ultra","items":[
            {"app":"codex","key":"codex:one","title":"Release","folder":"demo","line":"Done"},
            {"app":"codex","key":"codex:one","title":"Duplicate"},
            {"app":"codex","key":"claude:wrong"},
            {"app":"claude","key":"claude:hidden","hidden":true},
            {"app":"claude","key":"claude:child","parent":"codex:root"}
        ]}""")
        assertTrue(parseIndexMatches(reply,"New").isEmpty())
        val result = parseIndexMatches(reply,"Ultra")
        assertEquals(listOf("one", "child"), result.map { it.id })
        assertEquals("Release", result.first().title)
        assertEquals("root", result.last().parent)
        assertEquals("codex", result.last().parentApp)
    }

    @Test fun aComputerReappearsWhileReadingWithoutChangingTheCurrentChat() {
        val a = Computer("a", "A", true)
        val b = Computer("b", "B", false)
        val original = ReaderState(screen=Screen.Reading, origin="demo", scope="first",
            account=Account(listOf(a, b),"user"), device=a, chat=Chat("same","Same"))
        val fresh = readAccountState(JSONObject("""{"email":"user","voice":{"cap_s":7200,"used_s":150},
            "devices":[{"id":"a","label":"A","connectable":true},{"id":"b","label":"B","connectable":true}]}"""))
        val after = original.applyPresence(original, fresh)
        assertTrue(after.account!!.devices.last().connectable)
        assertEquals(7200, after.account!!.voiceCap)
        assertEquals(150, after.account!!.voiceUsed)
        assertEquals(a, after.device)
        assertEquals(original.chat, after.chat)
        assertEquals(Screen.Reading, after.screen)
        val switched = original.copy(device=b)
        assertTrue(switched.applyPresence(original, fresh).device!!.connectable)
        val moved = original.copy(scope="other")
        assertSame(moved, moved.applyPresence(original, fresh))
        assertSame(original, original.applyPresence(original, fresh.copy(email="other")))
        assertSame(after, after.applyPresence(original, fresh))
    }
}
