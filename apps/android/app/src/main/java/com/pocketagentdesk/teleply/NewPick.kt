package com.pocketagentdesk.teleply

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.key
import androidx.compose.ui.Modifier
import java.util.Locale

/**
 * What the model row and the gold bar show, on the main page and in the panel alike. A plain value: the main page keeps the
 * last one while the workspace belongs to an open conversation.
 */
@Immutable
internal data class NewPick(
    val app: String = "",
    /** The model's name. Empty: this assistant has no models to show. */
    val title: String = "",
    /** The levels in the phone's language, the weakest first, and 一直做 behind them where the computer offers it. */
    val names: List<String> = emptyList(),
    /** How many of [names] are levels. */
    val levels: Int = 0,
    /** The one in use. Null: the computer has not said which. */
    val selected: Int? = null,
    val fast: Boolean = false,
    val offersFast: Boolean = false,
    /** The computer says nothing about Fast, an older Teleply there: the button stays in its place and a tap says why. */
    val fastSilent: Boolean = false,
    /** There are models to choose from. */
    val choosable: Boolean = false,
    /** Stays the same as long as the bar is the same bar: assistant, model and levels. 一直做 may join them later. */
    val rail: List<String> = emptyList(),
) {
    /** The bar has something to choose. */
    val bar: Boolean get() = levels > 0 && names.size > 1

    /** The word beside the model's name, for the level under the finger ([at]) or the one in use. */
    fun level(at: Int? = null): String =
        names.getOrNull(at ?: selected ?: -1) ?: if (levels == 0) "" else newLabel("默认", "Default")

    fun goal(at: Int? = null): Boolean = names.size > levels && (at ?: selected) == names.lastIndex
}

internal fun NewChatOptions.pick(): NewPick {
    val zh = Locale.getDefault().language == "zh"
    fun org.json.JSONObject.named() = string("label").ifBlank { string("id") }
    val levels = efforts.map { row ->
        val id = row.string("id")
        when {
            zh && effortName(id) != id -> effortName(id)
            !zh && id.all { it.isLetter() } -> id.replaceFirstChar { it.uppercase() }
            else -> row.named()
        }
    }
    val goal = if (levels.isNotEmpty() && offers("goal")) listOf(newLabel("一直做", "Goal")) else emptyList()
    val names = levels + goal
    val picked = draft.string("new_model")
    val title = when {
        model != null -> model.named()
        picked.isNotEmpty() -> draft.string("new_model_label").ifBlank { picked }
        models.isEmpty() -> options.string("default_model_label")
        else -> options.string("default_model_label").ifBlank { newLabel("自动", "Automatic") }
    }
    return NewPick(
        app = app, title = title, names = names, levels = levels.size,
        selected = if (mode == "goal" && goal.isNotEmpty()) names.lastIndex
            else efforts.indexOfFirst { it.string("id") == effort }.takeIf { it >= 0 },
        fast = fast, offersFast = offersFast, fastSilent = fastSilent, choosable = models.isNotEmpty(),
        rail = listOf(app, model?.string("id").orEmpty()) + efforts.map { it.string("id") },
    )
}

internal fun WorkspaceState.newPick(catalog: AgentCatalogSnapshot): NewPick = firstOptions(catalog).pick()

/** The gold bar was let go at [index] of [NewPick.names]. */
internal fun WorkspaceController.pickNewLevel(index: Int) {
    val options = state.value.firstOptions(catalog())
    when {
        index in options.efforts.indices -> selectNewEffort(options.efforts[index].string("id"))
        index == options.efforts.size && options.mode != "goal" -> toggleNewMode("goal")
    }
}

/**
 * The gold bar of a new conversation. The main page and the panel show the same draft through it, so they can never differ.
 * [preview]: the stop under the finger, for the word beside the model; null once it is let go.
 */
@Composable
internal fun NewEffortBar(pick: NewPick, enabled: Boolean, modifier: Modifier = Modifier, pull: GoldPull? = null,
                          preview: (Int?) -> Unit, choose: (Int) -> Unit) {
    if (!pick.bar) return
    key(pick.rail) {
        ChampagneRail(pick.names, pick.selected ?: -1, newLabel("推理强度", "Reasoning"), enabled, peak = pick.levels - 1,
            fast = pick.fast, goal = pick.names.size > pick.levels, modifier = modifier, pull = pull, preview = preview, choose = choose)
    }
}
