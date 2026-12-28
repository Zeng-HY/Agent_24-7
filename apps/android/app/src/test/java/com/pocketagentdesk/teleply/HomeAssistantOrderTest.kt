package com.pocketagentdesk.teleply

import android.content.Context
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h780dp", application = android.app.Application::class)
class HomeAssistantOrderTest {
    @get:Rule val compose = createComposeRule()
    private val prefs get() = RuntimeEnvironment.getApplication().getSharedPreferences("order-test", Context.MODE_PRIVATE)
    private val apps = listOf("a", "b", "c")
    private fun order() = HomeAssistantOrder(prefs, "one")

    @Test fun reorderAndResetKeepTheFilterIndependent() {
        val model = order()
        var selected by mutableStateOf(setOf("b"))
        compose.setContent {
            TeleplyTheme("dark") {
                val options = model.visible(apps, apps)
                var editing by remember { mutableStateOf(false) }
                Column {
                    if (editing) HomeOrderEditor(options, model) { editing = false }
                    else HomeSources(options, selected, { selected = it }) { editing = true }
                }
            }
        }
        compose.onNodeWithTag("home-assistant-order").performClick()
        compose.onNodeWithTag("home-up-a").assertIsNotEnabled()
        compose.onNodeWithTag("home-up-c").performClick()
        compose.onNodeWithTag("home-up-c").performClick()
        compose.onNodeWithTag("home-up-c").assertIsNotEnabled()
        assertEquals(listOf("c", "a", "b"), order().visible(apps, apps))
        assertEquals(apps, HomeAssistantOrder(prefs, "another").visible(apps, apps))
        compose.onNodeWithTag("home-order-reset").performClick()
        compose.onNodeWithTag("home-order-done").performClick()
        compose.onNodeWithTag("home-sources").assertExists()
        assertEquals(apps, order().visible(apps, apps))
        assertEquals(setOf("b"), selected)
    }

    @Test fun changingAvailabilityPreservesMissingIdsAndTimeOrder() {
        val model = order()
        model.move(apps, "c", -1)
        model.move(model.visible(listOf("a", "b"), apps), "b", -1)
        assertEquals(listOf("b", "c", "a", "d"), order().visible(apps + "d", apps))
        val topics = listOf("a", "b", "a").mapIndexed { n, app ->
            val item = DeskItem("$app:$n", app, at = n.toLong() + 1, folder = "same")
            val row = DeskRow("thread:" + item.key, "one", "", false, 2, item.at, 1, listOf(item))
            HomeThing(row, listOf(HomeMember(item, null)))
        }
        val rows = HomeBoard(topics).sorted(HomeOrder.Newest)
        val groups = homeSections(rows, HomeGroup.Assistant, model.visible(apps, apps))
        assertEquals(listOf("b", "a"), groups.keys.toList())
        assertEquals(listOf(3L, 1L), groups.getValue("a").map { it.at })
        assertEquals(rows, homeSections(rows, HomeGroup.Project, apps).values.single())
    }
}
