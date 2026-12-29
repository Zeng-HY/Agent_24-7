package com.pocketagentdesk.teleply

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NewFoldersTest {
    private fun row(path: String, name: String = "", own: Boolean = false) =
        JSONObject().put("path", path).put("name", name).apply { if (own) put("own", true) }

    private val rows = listOf(row("D:\\work\\site", "site"), row("D:\\work\\notes"), row("D:\\home\\Site", "Site"),
        row("C:\\runs\\2026-12-28-1", "2026-12-28-1", own = true), row("D:\\work\\quant", "quant"), row("d:/work/quant/", "quant"))

    private fun names(list: List<NewFolder>) = list.map { it.name }

    @Test fun usedFromThisPhoneThenWhereTheNewestConversationsWorkThenTheComputersOrder() {
        assertEquals(listOf("site", "notes", "Site", "quant"), names(newFolders(rows)))
        assertEquals(listOf("quant", "notes", "site", "Site"),
            names(newFolders(rows, recent = listOf("d:/work/quant"), newest = listOf("D:\\work\\notes"))))
        // A project's name instead of its path, as for a conversation without a record.
        assertEquals("notes", newFolders(rows, newest = listOf("Notes")).first().name)
    }

    @Test fun aParentOnlyBesideTheSameNameAndAConversationsOwnFolderOnlyWhenChosen() {
        val list = newFolders(rows)
        assertEquals(listOf("work", "", "home", ""), list.map { it.parent })
        assertFalse("2026-12-28-1" in names(list))
        assertTrue("2026-12-28-1" in names(newFolders(rows, chosen = "C:/runs/2026-12-28-1")))
        // Chosen elsewhere, and this list does not have it.
        assertEquals("other", newFolders(rows, chosen = "E:\\far\\other").first().name)
        assertEquals(1, newFolders(emptyList(), chosen = "E:\\far\\other").size)
    }

    @Test fun findsByNameAndByThePathOnlyWhenNoNameHasIt() {
        val list = newFolders(rows)
        assertEquals(listOf("site", "Site"), names(list.find(" SITE ")))
        assertEquals(listOf("site", "notes", "quant"), names(list.find("work")))
        assertEquals(listOf("Site"), names(list.find("d:\\home")))
        assertEquals(list, list.find("  "))
        assertTrue(list.find("nothing").isEmpty())
    }

    private fun options(app: String, models: JSONObject, current: Boolean = true) =
        NewChatOptions(app, JSONObject().put("models", models), JSONObject(), AgentCatalogSnapshot.Builtin, if (current) setOf("models") else emptySet())

    @Test fun anOlderComputerSaysNothingAboutNewFolders() {
        val old = JSONObject().put("models", JSONArray())
        assertTrue(options("claude", old).folderSilent)
        assertFalse(options("claude", old, current = false).folderSilent)
        assertFalse(options("deepseek", old).folderSilent)
        assertFalse(options("codex", JSONObject().put("teleply_new", JSONObject().put("create_folder", false))).folderSilent)
        assertTrue(options("codex", old).offersDefault)
        assertFalse(options("deepseek", old).offersDefault)
    }
}
