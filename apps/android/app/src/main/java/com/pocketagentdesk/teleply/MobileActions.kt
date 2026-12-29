package com.pocketagentdesk.teleply

import org.json.JSONObject

/**
 * A slash command advertised by `GET /api/composer/commands?app=...&id=...` ([name] has no leading `/`).
 */
data class ComposerCommand(
    val name: String,
    val text: String,
    val title: String,
    val detail: String = "",
    val input: String = "",
    val scope: String = "",
)

fun parseComposerCommands(json: JSONObject): List<ComposerCommand> =
    json.rows("items") { item ->
        val rawName = item.string("name").trim().removePrefix("/")
        if (rawName.isBlank()) null
        else {
            val text = item.string("text").trim().ifBlank { "/$rawName" }
            ComposerCommand(
                name = rawName,
                text = text,
                title = item.string("title").trim().ifBlank { text },
                detail = item.string("detail").trim(),
                input = item.string("input").trim(),
                scope = item.string("scope").trim(),
            )
        }
    }.filterNotNull()

/** Goal state reported inside Codex `control.raw.mobile_actions.goal`. */
data class MobileGoal(
    val objective: String,
    val status: String,
)

fun goalStatusLabel(status: String): String = when (status.lowercase()) {
    "active" -> "进行中"
    "paused" -> "已暂停"
    "complete", "completed" -> "已完成"
    else -> status.ifBlank { "未知" }
}

/**
 * Codex dev.102 `control.raw.mobile_actions`:
 * `{"commands":["compact","plan","goal","persistent"],"managed":true,"goal_known":true,"goal":{"objective":"...","status":"active"}}`.
 *
 * [managedSupported] reflects `mobile_actions.managed` (whether optional background execution is offered),
 * strictly separate from top-level `control.raw.managed` (whether the current running turn is hosted in background).
 */
data class MobileActions(
    val present: Boolean = false,
    val commands: Set<String> = emptySet(),
    val managedSupported: Boolean = false,
    val goalKnown: Boolean = false,
    val goal: MobileGoal? = null,
)

fun parseMobileActions(raw: JSONObject): MobileActions {
    val obj = raw.optJSONObject("mobile_actions") ?: return MobileActions(present = false)
    val cmds = obj.optJSONArray("commands")?.let { arr ->
        (0 until arr.length())
            .mapNotNull { arr.optString(it, "").trim().removePrefix("/").lowercase().takeIf(String::isNotBlank) }
            .toSet()
    } ?: emptySet()
    val goalObj = obj.optJSONObject("goal")
    val goal = goalObj?.let { g ->
        val objective = g.string("objective").trim()
        val status = g.string("status").trim().lowercase()
        if (objective.isNotBlank() || status.isNotBlank()) MobileGoal(objective, status) else null
    }
    return MobileActions(
        present = true,
        commands = cmds,
        managedSupported = obj.optBoolean("managed", false),
        goalKnown = obj.optBoolean("goal_known", false),
        goal = goal,
    )
}

fun isCompacting(raw: JSONObject): Boolean = raw.optBoolean("compacting", false)

fun isCompacting(rawJson: String): Boolean =
    runCatching { JSONObject(rawJson).optBoolean("compacting", false) }.getOrDefault(false)

private fun JSONObject.safeStrings(key: String): List<String> =
    optJSONArray(key)?.let { arr ->
        (0 until arr.length()).mapNotNull { arr.optString(it, "").trim().takeIf(String::isNotBlank) }
    } ?: emptyList()

/**
 * Returns a legal non-persistent default effort for [model].
 * Used when switching models, leaving Persistent mode for Plan/Default/Managed, etc.
 */
fun legalDefaultEffort(model: JSONObject?): String {
    val efforts = model?.safeStrings("efforts").orEmpty().filter { it != "persistent" }
    val declared = model?.string("default_effort").orEmpty().trim()
    if (declared.isNotBlank() && declared != "persistent" && (efforts.isEmpty() || declared in efforts)) {
        return declared
    }
    return when {
        "medium" in efforts -> "medium"
        "high" in efforts -> "high"
        efforts.isNotEmpty() -> efforts.first()
        else -> "high"
    }
}

/**
 * Resolved Codex mobile composer capabilities combining `control.raw.mobile_actions` (dev.102+),
 * fallback `composer/commands` & `capabilities_now` (older hosts), and the selected model's efforts.
 */
data class CodexMobileCaps(
    val mobileActions: MobileActions,
    val effectiveCommands: Set<String>,
    val selectedModel: JSONObject?,
    val visibleEfforts: List<String>,
    val commandSupportsPersistent: Boolean,
    val persistentSupported: Boolean,
    val canCompact: Boolean,
    val canPlan: Boolean,
    val canGoalManager: Boolean,
    val canGoalStatus: Boolean,
    val canGoalPause: Boolean,
    val canGoalResume: Boolean,
    val canGoalClear: Boolean,
    val canManaged: Boolean,
    val turnManaged: Boolean,
    val compacting: Boolean,
    val compactStarted: Long,
    val running: Boolean,
) {
    /** Whether the bottom-bar Codex gear/mode entry has anything actionable to offer. */
    val hasModePanel: Boolean
        get() = canPlan || persistentSupported || canGoalManager || canManaged || canCompact
}

fun resolveCodexMobileCaps(
    raw: JSONObject,
    saved: JSONObject,
    fetchedCommands: List<ComposerCommand>,
    liveCaps: AgentCapabilities,
    hasLiveCaps: Boolean,
): CodexMobileCaps {
    val mobileActions = parseMobileActions(raw)
    val fetchedNames = fetchedCommands.map { it.name.lowercase() }.toSet()
    val effectiveCommands = if (mobileActions.present) mobileActions.commands else fetchedNames
    val currentSettings = raw.optJSONObject("settings") ?: JSONObject()
    val chosenSettings = saved.optJSONObject("settings") ?: currentSettings
    val models = raw.optJSONObject("catalog")?.rows("models") { it }.orEmpty()
    val modelId = chosenSettings.string("model").ifBlank { currentSettings.string("model") }
    val selectedModel = models.find { it.string("id") == modelId }
    val modelEfforts = lowFirst(selectedModel?.safeStrings("efforts").orEmpty()) { it }
    val commandSupportsPersistent = "persistent" in effectiveCommands
    val persistentSupported = "persistent" in modelEfforts && commandSupportsPersistent
    val visibleEfforts = modelEfforts.filter { it != "persistent" || commandSupportsPersistent }
    val rawCapsNow = raw.optJSONObject("capabilities_now")
    val rawNowSettings = rawCapsNow?.optJSONArray("settings")?.let { arr ->
        (0 until arr.length()).mapNotNull { arr.optString(it, "").takeIf(String::isNotBlank) }.toSet()
    }
    val sendAllowed = "send" in liveCaps.sendModes
    val canPlan = if (mobileActions.present) {
        val blockedByNow = rawNowSettings != null && "mode" !in rawNowSettings
        !blockedByNow && (
            "plan" in effectiveCommands ||
                (rawNowSettings != null && "mode" in rawNowSettings && raw.string("route") != "apptools")
            )
    } else {
        rawNowSettings?.contains("mode") ?: modeAvailable(liveCaps, "codex.v1", hasLiveCaps)
    }
    val canCompact = "compact" in effectiveCommands && sendAllowed
    val canGoalManager = !persistentSupported && "goal" in effectiveCommands && sendAllowed
    val compacting = raw.optBoolean("compacting", false)
    val running = raw.optBoolean("running", false) || compacting
    val goal = mobileActions.goal
    val hasKnownGoal = mobileActions.goalKnown && goal != null
    return CodexMobileCaps(
        mobileActions = mobileActions,
        effectiveCommands = effectiveCommands,
        selectedModel = selectedModel,
        visibleEfforts = visibleEfforts,
        commandSupportsPersistent = commandSupportsPersistent,
        persistentSupported = persistentSupported,
        canCompact = canCompact,
        canPlan = canPlan,
        canGoalManager = canGoalManager,
        canGoalStatus = canGoalManager && !running,
        canGoalPause = canGoalManager && !running && hasKnownGoal && goal?.status == "active",
        canGoalResume = canGoalManager && !running && hasKnownGoal && goal?.status == "paused",
        canGoalClear = canGoalManager && !running && hasKnownGoal,
        canManaged = mobileActions.managedSupported,
        turnManaged = raw.optBoolean("managed", false),
        compacting = compacting,
        compactStarted = raw.optLong("compact_started", 0L),
        running = running,
    )
}

/** Current logical Codex execution mode derived from next-message or server settings. */
fun codexModeKey(settings: JSONObject?): String = when {
    settings == null -> "default"
    settings.string("mode") == "plan" -> "plan"
    settings.string("effort") == "persistent" -> "persistent"
    settings.optBoolean("managed", false) -> "managed"
    else -> "default"
}

private fun JSONObject.clearManaged(current: JSONObject): JSONObject {
    if (current.optBoolean("managed", false)) put("managed", false) else remove("managed")
    return this
}

private fun modelFor(chosen: JSONObject, current: JSONObject, models: List<JSONObject>): JSONObject? {
    val id = chosen.string("model").ifBlank { current.string("model") }
    return models.find { it.string("id") == id }
}

/** Switch next message to Plan mode; exits Persistent to the model's legal default effort and clears managed. */
fun codexSelectPlan(chosen: JSONObject, current: JSONObject, models: List<JSONObject>): JSONObject {
    val next = JSONObject(chosen.toString()).put("mode", "plan").clearManaged(current)
    if (next.string("effort") == "persistent") {
        next.put("effort", legalDefaultEffort(modelFor(next, current, models)))
    }
    return next
}

/** Cancel Plan mode back to default mode, keeping the selected model and effort. */
fun codexCancelPlan(chosen: JSONObject, current: JSONObject): JSONObject =
    JSONObject(chosen.toString()).put("mode", "default").clearManaged(current)

/** Return next message to plain default mode (exits Plan, Persistent, and Managed). */
fun codexSelectDefaultMode(chosen: JSONObject, current: JSONObject, models: List<JSONObject>): JSONObject {
    val next = JSONObject(chosen.toString()).put("mode", "default").clearManaged(current)
    if (next.string("effort") == "persistent") {
        next.put("effort", legalDefaultEffort(modelFor(next, current, models)))
    }
    return next
}

/** Select Persistent (`∞`) mode: sets `effort="persistent"`, `mode="default"`, clears `managed`. */
fun codexSelectPersistent(chosen: JSONObject, current: JSONObject): JSONObject =
    JSONObject(chosen.toString()).put("effort", "persistent").put("mode", "default").clearManaged(current)

/** Select a specific effort level; picking Persistent switches to default mode, other levels exit Persistent. */
fun codexSelectEffort(chosen: JSONObject, current: JSONObject, effort: String): JSONObject =
    if (effort == "persistent") codexSelectPersistent(chosen, current)
    else JSONObject(chosen.toString()).put("effort", effort)

/** Toggle optional background execution (`settings.managed=true, mode="default"`). */
fun codexSelectManaged(chosen: JSONObject, current: JSONObject, models: List<JSONObject>, enabled: Boolean): JSONObject {
    val next = JSONObject(chosen.toString())
    if (!enabled) return next.clearManaged(current)
    next.put("managed", true).put("mode", "default")
    if (next.string("effort") == "persistent") {
        next.put("effort", legalDefaultEffort(modelFor(next, current, models)))
    }
    return next
}

/** Switch model and reset effort to a legal default for that model. */
fun codexSelectModel(chosen: JSONObject, model: JSONObject): JSONObject =
    JSONObject(chosen.toString())
        .put("model", model.string("id"))
        .put("effort", legalDefaultEffort(model))

// --- Slash command parsing, filtering, and Codex action classification ----------------------------------------

private val SlashLineRegex = Regex("^/([A-Za-z][\\w:.-]{0,63})(?:\\s+([\\s\\S]*))?$")

data class ParsedSlash(val name: String, val args: String)

fun parseSlashCommand(text: String): ParsedSlash? {
    val match = SlashLineRegex.matchEntire(text.trim()) ?: return null
    return ParsedSlash(match.groupValues[1], match.groupValues[2].trim())
}

/**
 * Returns the command-name prefix while the user is typing a slash command at the beginning of the box
 * (e.g. `"/"` -> `""`, `"/co"` -> `"co"`), or null once arguments/spaces or normal text are typed.
 */
fun slashTriggerQuery(text: String): String? {
    if (!text.startsWith("/")) return null
    val rest = text.substring(1)
    if (rest.any { it.isWhitespace() }) return null
    return if (rest.isEmpty() || rest.matches(Regex("[A-Za-z][\\w:.-]{0,63}"))) rest else null
}

private val FallbackCodexCommandMeta = mapOf(
    "compact" to ComposerCommand("compact", "/compact", "压缩上下文", "把较早的对话压成摘要，腾出上下文", "", "内置命令"),
    "plan" to ComposerCommand("plan", "/plan", "计划模式", "先制定计划，确认后执行", "任务", "内置命令"),
    "goal" to ComposerCommand("goal", "/goal", "长任务目标", "设定、查看或管理长任务目标", "目标", "内置命令"),
    "persistent" to ComposerCommand("persistent", "/persistent", "持续模式", "需要支持 Persistent 的模型，适合长任务", "任务", "内置命令"),
)

/**
 * Commands displayed in the `/` popup for the current conversation.
 * For Codex, filters strictly by [codexCaps] so unsupported commands are never offered, and merges
 * `/goal` with `/persistent` on models that support Persistent.
 */
fun filterSlashCommands(
    fetchedCommands: List<ComposerCommand>,
    query: String,
    codexCaps: CodexMobileCaps?,
): List<ComposerCommand> {
    val q = query.trim().lowercase()
    val base = if (codexCaps == null) {
        fetchedCommands
    } else {
        val byName = fetchedCommands.associateBy { it.name.lowercase() }
        val orderedNames = linkedSetOf<String>()
        fetchedCommands.forEach { orderedNames += it.name.lowercase() }
        if (codexCaps.mobileActions.present) {
            listOf("compact", "plan", "persistent", "goal").forEach { name ->
                if (name in codexCaps.effectiveCommands) orderedNames += name
            }
        }
        orderedNames.mapNotNull { name ->
            val allowed = when (name) {
                "compact" -> codexCaps.canCompact
                "plan" -> codexCaps.canPlan
                "persistent" -> codexCaps.persistentSupported
                "goal" -> if (codexCaps.persistentSupported) {
                    // When merged with /persistent, keep the default browse list uncluttered without a second goal manager,
                    // while still matching if the user explicitly types `/g...`.
                    q.isNotEmpty() && "goal".startsWith(q)
                } else {
                    codexCaps.canGoalManager
                }
                else -> false
            }
            if (!allowed) return@mapNotNull null
            val rawItem = byName[name] ?: FallbackCodexCommandMeta[name] ?: return@mapNotNull null
            if (codexCaps.persistentSupported && (name == "persistent" || name == "goal")) {
                rawItem.copy(
                    title = if (name == "persistent") "持续模式 ∞" else "持续模式 ∞（/goal 同义）",
                    detail = "开启 Persistent 持续推进长任务，与其他强度互斥",
                )
            } else {
                rawItem
            }
        }
    }
    if (q.isEmpty()) return base
    return base.filter { cmd ->
        cmd.name.lowercase().startsWith(q) || cmd.title.lowercase().contains(q)
    }
}

sealed class CodexSlashAction {
    /** Regular chat message or supported `/plan <task>` / `/persistent <task>` / `/goal <task>` (`intent="start"`). */
    data object NormalSend : CodexSlashAction()
    /** Bare `/compact` when supported and idle; must ask user confirmation first. */
    data object ConfirmCompact : CodexSlashAction()
    /** Standalone `/goal status|pause|resume|clear` sent on `send` channel without draft attachments/settings. */
    data class StandaloneCommand(val text: String) : CodexSlashAction()
    /** Bare `/plan`: selects Plan mode for next message without sending text. */
    data object SelectPlanMode : CodexSlashAction()
    /** Bare `/persistent` (or bare `/goal` on a persistent-capable model): selects Persistent (`∞`) without sending text. */
    data object SelectPersistentMode : CodexSlashAction()
    /** Refused cleanly; never falls through as plain chat text. */
    data class Refused(val reason: String) : CodexSlashAction()
}

private val GoalSubcommands = setOf("status", "pause", "resume", "clear")

fun classifyCodexSlash(text: String, caps: CodexMobileCaps, running: Boolean): CodexSlashAction {
    val parsed = parseSlashCommand(text) ?: return CodexSlashAction.NormalSend
    val name = parsed.name.lowercase()
    val args = parsed.args.trim()
    val busy = running || caps.compacting
    return when (name) {
        "compact" -> when {
            !caps.canCompact -> CodexSlashAction.Refused("当前对话不支持压缩上下文。")
            args.isNotEmpty() -> CodexSlashAction.Refused("Codex 的 /compact 不接受参数，请单独发送。")
            busy -> CodexSlashAction.Refused("请等当前轮次结束后再压缩上下文。")
            else -> CodexSlashAction.ConfirmCompact
        }
        "plan" -> when {
            !caps.canPlan -> CodexSlashAction.Refused("当前电脑或路由暂不支持计划模式。")
            args.isEmpty() -> if (busy) CodexSlashAction.Refused("请等本轮结束后再切换模式。") else CodexSlashAction.SelectPlanMode
            "plan" !in caps.effectiveCommands -> CodexSlashAction.Refused("请先在模式面板选择计划模式，再直接发送任务。")
            else -> CodexSlashAction.NormalSend
        }
        "persistent" -> when {
            !caps.persistentSupported -> CodexSlashAction.Refused("当前模型不支持 Persistent，请先选择支持的模型。")
            args.isEmpty() -> if (busy) CodexSlashAction.Refused("请等本轮结束后再切换模式。") else CodexSlashAction.SelectPersistentMode
            else -> CodexSlashAction.NormalSend
        }
        "goal" -> if (caps.persistentSupported) {
            val sub = args.lowercase()
            when {
                sub in GoalSubcommands -> when {
                    "goal" !in caps.effectiveCommands -> CodexSlashAction.Refused("当前对话不支持目标管理命令。")
                    busy -> CodexSlashAction.Refused("请等当前轮次结束后再管理目标。")
                    else -> CodexSlashAction.StandaloneCommand("/goal $sub")
                }
                args.isEmpty() -> if (busy) CodexSlashAction.Refused("请等本轮结束后再切换模式。") else CodexSlashAction.SelectPersistentMode
                else -> CodexSlashAction.NormalSend
            }
        } else {
            val sub = args.lowercase()
            when {
                !caps.canGoalManager -> CodexSlashAction.Refused("当前电脑或对话不支持 /goal。")
                args.isEmpty() -> if (busy) CodexSlashAction.Refused("请等当前轮次结束后再查看目标。") else CodexSlashAction.StandaloneCommand("/goal status")
                sub in GoalSubcommands -> when {
                    busy -> CodexSlashAction.Refused("请等当前轮次结束后再管理目标。")
                    sub != "status" && caps.mobileActions.goalKnown && caps.mobileActions.goal == null ->
                        CodexSlashAction.Refused("当前没有可操作的目标。")
                    sub == "pause" && caps.mobileActions.goalKnown && caps.mobileActions.goal?.status != "active" ->
                        CodexSlashAction.Refused("当前目标未在运行，无需暂停。")
                    sub == "resume" && caps.mobileActions.goalKnown && caps.mobileActions.goal?.status != "paused" ->
                        CodexSlashAction.Refused("当前目标未暂停，无需恢复。")
                    else -> CodexSlashAction.StandaloneCommand("/goal $sub")
                }
                else -> CodexSlashAction.NormalSend
            }
        }
        else -> CodexSlashAction.NormalSend
    }
}

// --- Compaction status & feedback -----------------------------------------------------------------------------

enum class CompactStatus { Idle, Compacting, Succeeded, Unconfirmed, Failed }

data class CompactFeedback(
    val status: CompactStatus,
    val percent: Int?,
    val label: String,
    val detail: String,
    val startedSeconds: Long = 0L,
)

fun runtimeContextPercent(runtime: JSONObject?): Int? =
    runtime?.takeIf { it.string("context_state") == "available" && it.has("percent") }
        ?.optDouble("percent")
        ?.let { Math.round(it).toInt().coerceIn(0, 100) }

fun compactFeedback(
    raw: JSONObject,
    runtime: JSONObject?,
    unconfirmedCompact: Boolean = false,
): CompactFeedback {
    val percent = runtimeContextPercent(runtime)
    val usageNote = if (percent != null) "当前上下文已用约 $percent%" else "把较早对话整理成摘要，腾出上下文"
    if (raw.optBoolean("compacting", false)) {
        return CompactFeedback(
            status = CompactStatus.Compacting,
            percent = percent,
            label = "压缩中…",
            detail = if (percent != null) "正在压缩上下文（当前约 $percent%）" else "正在压缩上下文…",
            startedSeconds = raw.optLong("compact_started", 0L),
        )
    }
    if (unconfirmedCompact) {
        return CompactFeedback(
            status = CompactStatus.Unconfirmed,
            percent = percent,
            label = "未确认",
            detail = "上次压缩结果未确认，请先核对，不会自动重发",
        )
    }
    val nativeNotice = raw.string("native_notice").trim()
    val nativeFailed = raw.optBoolean("native_failed", false)
    if (nativeNotice.isNotBlank()) {
        val status = when {
            !nativeFailed -> CompactStatus.Succeeded
            nativeNotice.contains("未确认") -> CompactStatus.Unconfirmed
            else -> CompactStatus.Failed
        }
        val label = when (status) {
            CompactStatus.Succeeded -> "压缩完成"
            CompactStatus.Unconfirmed -> "未确认"
            else -> "压缩失败"
        }
        val fullDetail = if (percent != null) "$nativeNotice · 已用约 $percent%" else nativeNotice
        return CompactFeedback(
            status = status,
            percent = percent,
            label = label,
            detail = fullDetail,
        )
    }
    return CompactFeedback(
        status = CompactStatus.Idle,
        percent = percent,
        label = if (percent != null) "已用 $percent%" else "可用",
        detail = usageNote,
    )
}
