import Foundation

/// A long-running task goal reported by the computer in `control.raw.mobile_actions.goal`.
public struct CodexGoal: Sendable, Equatable {
    public var objective: String
    /// Computer status: "active", "paused", or "complete".
    public var status: String

    public init(objective: String, status: String) {
        self.objective = objective
        self.status = status
    }

    public var isActive: Bool { status == "active" }
    public var isPaused: Bool { status == "paused" }
    public var isComplete: Bool { status == "complete" }
}

/// The live state of a Codex context compaction on this conversation.
public enum CompactStatus: Sendable, Equatable {
    case idle
    case requesting
    case compacting(started: Int)
    case succeeded(String)
    case unconfirmed(String)

    public var isActive: Bool {
        switch self {
        case .requesting, .compacting: return true
        default: return false
        }
    }
}

/// What execution mode the next Codex message will use.
public enum CodexMode: String, Sendable, Equatable {
    case `default`
    case plan
    case persistent
    case managed
}

/// The result of checking a bare Codex slash command typed into the composer box.
public enum CodexSlashAction: Sendable, Equatable {
    /// Update next-message settings (for `/plan`, `/persistent`, or merged `/goal`).
    case selectSettings(settings: JSONValue, notice: String, hint: String)
    /// Run a standalone idle command without attachments, references, or draft settings.
    case runCommand(String)
    /// Refuse without sending as plain chat text.
    case refuse(String)
}

/// Resolved capabilities and state for the Codex mobile composer input bar and action panel.
///
/// Protocol (dev.102):
/// - Reads `control.raw["mobile_actions"]` when present:
///   `{"commands":["compact","plan","goal","persistent"],"managed":true,"goal_known":true,"goal":{"objective":"...","status":"active"}}`.
/// - `mobile_actions.managed` means optional background execution is supported; `control.raw["managed"]` means the
///   currently running turn is already managed by Teleply.
/// - Older computers without `mobile_actions` fall back strictly to actual `GET composer/commands` items and
///   `capabilities_now`, never force-enabling commands or sending them as plain text.
public struct CodexMobileActions: Sendable, Equatable {
    /// True when the computer sent `control.raw.mobile_actions` (dev.102+).
    public var hasMobileActions: Bool
    /// Normalized command names supported on the current route (without leading `/`, lowercased).
    public var commands: Set<String>
    /// Whether next-message Plan mode (`settings.mode = "plan"`) can be selected.
    public var canPlan: Bool
    /// Whether `/compact` is supported on this route.
    public var supportsCompact: Bool
    /// Whether the current/saved model supports `persistent` effort AND `commands` contains `persistent`.
    /// When true, `/goal` and `/persistent` are merged and no separate Goal manager is shown.
    public var supportsPersistent: Bool
    /// True when `/goal` and `/persistent` are synonymous (`== supportsPersistent`).
    public var mergesGoalWithPersistent: Bool
    /// Whether a separate Goal manager is shown (only when `commands` has `goal` and NOT `supportsPersistent`).
    public var supportsGoal: Bool
    /// Whether optional background execution (`settings.managed = true, mode = "default"`) is offered.
    public var supportsManaged: Bool
    /// Whether the currently running turn is already hosted/managed by Teleply (`control.raw.managed`).
    public var turnManaged: Bool
    /// Whether the computer knows the current Goal state (`mobile_actions.goal_known`).
    public var goalKnown: Bool
    /// Current computer-reported Goal, if any.
    public var goal: CodexGoal?
    /// Current/saved model id used for capability evaluation.
    public var modelID: String
    /// Effective next-message mode from saved settings or server settings.
    public var activeMode: CodexMode
    /// Whether the conversation is currently idle and reachable for standalone commands.
    public var canRunIdleCommand: Bool

    public init(hasMobileActions: Bool = false, commands: Set<String> = [], canPlan: Bool = false,
                supportsCompact: Bool = false, supportsPersistent: Bool = false,
                supportsGoal: Bool = false, supportsManaged: Bool = false, turnManaged: Bool = false,
                goalKnown: Bool = false, goal: CodexGoal? = nil, modelID: String = "",
                activeMode: CodexMode = .default, canRunIdleCommand: Bool = false) {
        self.hasMobileActions = hasMobileActions
        self.commands = commands
        self.canPlan = canPlan
        self.supportsCompact = supportsCompact
        self.supportsPersistent = supportsPersistent
        self.mergesGoalWithPersistent = supportsPersistent
        self.supportsGoal = supportsGoal
        self.supportsManaged = supportsManaged
        self.turnManaged = turnManaged
        self.goalKnown = goalKnown
        self.goal = goal
        self.modelID = modelID
        self.activeMode = activeMode
        self.canRunIdleCommand = canRunIdleCommand
    }

    public var canCompact: Bool { supportsCompact && canRunIdleCommand }
    public var canQueryGoalStatus: Bool { supportsGoal && canRunIdleCommand }
    public var canStartGoal: Bool { supportsGoal && canRunIdleCommand }
    public var canManageGoal: Bool { supportsGoal && canRunIdleCommand && goal != nil }
    public var canPauseGoal: Bool { canManageGoal && goal?.isActive == true }
    public var canResumeGoal: Bool { canManageGoal && goal?.isPaused == true }
    public var canClearGoal: Bool { canManageGoal }

    /// Whether the action panel has any supported action to display.
    public var hasAnyAction: Bool {
        canPlan || supportsPersistent || supportsManaged || supportsGoal || supportsCompact
    }

    /// Resolves Codex mobile actions from the computer's state, locally bound settings, and fetched `composer/commands`.
    public static func resolve(control: Control, saved: JSONValue, composerCommands: [JSONValue]?) -> CodexMobileActions {
        let raw = control.raw
        let capsNow = control.capabilitiesNow
        let mobile = raw["mobile_actions"]
        let hasMobile = mobile.isObject

        // Supported commands: from mobile_actions.commands on dev.102+, or strictly from actual composer/commands
        // on older computers (gated by capabilities_now.slash_commands when present).
        var commands = Set<String>()
        if hasMobile {
            for item in mobile["commands"].array {
                let name = normalizedCommandName(item.string())
                if !name.isEmpty { commands.insert(name) }
            }
        } else {
            let slashAllowed = !capsNow.isObject || !capsNow.has("slash_commands") || capsNow["slash_commands"].bool()
            if slashAllowed, let rows = composerCommands {
                for row in rows {
                    let rawName = row["name"].string().isEmpty ? row["text"].string() : row["name"].string()
                    let name = normalizedCommandName(rawName)
                    if !name.isEmpty { commands.insert(name) }
                }
            }
        }

        // Plan mode capability: respect capabilities_now.settings when supplied; otherwise mobile_actions.commands
        // or legacy Codex default.
        let canPlan: Bool
        if capsNow.isObject, capsNow.has("settings") {
            canPlan = capsNow["settings"].array.contains { $0.string() == "mode" }
        } else if hasMobile {
            canPlan = commands.contains("plan")
        } else {
            canPlan = raw["route"].string() != "apptools" || commands.contains("plan")
        }

        let currentSettings = raw["settings"]
        let chosenSettings = saved["settings"].isObject ? saved["settings"] : currentSettings
        let modelID = chosenSettings["model"].string().isEmpty ? currentSettings["model"].string() : chosenSettings["model"].string()
        let modelRow = codexModelRow(id: modelID, catalog: raw["catalog"])
        let modelEfforts = modelRow?["efforts"].array.map { $0.string().lowercased() } ?? []

        // Protocol rule 2: merge /goal and /persistent iff current/saved model supports persistent AND commands has persistent.
        let supportsPersistent = modelEfforts.contains("persistent") && commands.contains("persistent")
        let supportsGoal = !supportsPersistent && commands.contains("goal")
        let supportsCompact = commands.contains("compact")
        // Protocol rule 1 & 2: only mobile_actions.managed == true enables optional background execution.
        let supportsManaged = hasMobile && mobile["managed"].bool()
        let turnManaged = raw["managed"].bool()

        let goalKnown = hasMobile && mobile["goal_known"].bool()
        let parsedGoal: CodexGoal?
        if hasMobile, mobile["goal"].isObject {
            let objective = mobile["goal"]["objective"].string().trimmingCharacters(in: .whitespacesAndNewlines)
            if !objective.isEmpty {
                let status = mobile["goal"]["status"].string().lowercased()
                parsedGoal = CodexGoal(objective: objective, status: status.isEmpty ? "active" : status)
            } else {
                parsedGoal = nil
            }
        } else {
            parsedGoal = nil
        }

        let modeValue = chosenSettings["mode"].string().lowercased()
        let effortValue = chosenSettings["effort"].string().lowercased()
        let managedValue = chosenSettings["managed"].bool()
        let activeMode: CodexMode
        if modeValue == "plan" {
            activeMode = .plan
        } else if effortValue == "persistent" && supportsPersistent {
            activeMode = .persistent
        } else if managedValue && supportsManaged {
            activeMode = .managed
        } else {
            activeMode = .default
        }

        let idle = control.available && !control.running && !control.compacting && !control.sendDisabled

        return CodexMobileActions(
            hasMobileActions: hasMobile,
            commands: commands,
            canPlan: canPlan,
            supportsCompact: supportsCompact,
            supportsPersistent: supportsPersistent,
            supportsGoal: supportsGoal,
            supportsManaged: supportsManaged,
            turnManaged: turnManaged,
            goalKnown: goalKnown,
            goal: parsedGoal,
            modelID: modelID,
            activeMode: activeMode,
            canRunIdleCommand: idle
        )
    }

    /// Effort levels selectable for [modelID] in the Codex model menu: includes `persistent` only when both the model
    /// and the route's supported `commands` allow it.
    public func selectableEfforts(for modelID: String, catalog: JSONValue) -> [String] {
        guard let row = codexModelRow(id: modelID, catalog: catalog) else { return [] }
        let allowPersistent = commands.contains("persistent")
        return lowFirst(row["efforts"].array.map { $0.string() }.filter { effort in
            guard !effort.isEmpty else { return false }
            if effort.lowercased() == "persistent" { return allowPersistent }
            return true
        }) { $0 }
    }
}

/// Normalizes a slash command name to lowercase without a leading `/`.
public func normalizedCommandName(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("/") { text.removeFirst() }
    return text.lowercased()
}

/// Finds a model entry in Codex `catalog.models`.
public func codexModelRow(id: String, catalog: JSONValue) -> JSONValue? {
    guard !id.isEmpty else { return nil }
    return catalog["models"].array.first { $0["id"].string() == id }
}

/// A model's valid non-persistent default effort, used when leaving Persistent or switching to Plan/another model.
public func validDefaultCodexEffort(for model: JSONValue?) -> String {
    let nonPersistent = (model?["efforts"].array.map { $0.string() } ?? [])
        .filter { !$0.isEmpty && $0.lowercased() != "persistent" }
    let preferred = model?["default_effort"].string() ?? ""
    if !preferred.isEmpty, preferred.lowercased() != "persistent",
       nonPersistent.isEmpty || nonPersistent.contains(preferred) {
        return preferred
    }
    return nonPersistent.first ?? "high"
}

/// Next-message Codex settings after picking a model. Falls back to the new model's valid default effort if the
/// previous effort (including `persistent`) is not allowed on the new model.
public func codexSettingsSelectingModel(_ modelRow: JSONValue, from chosen: JSONValue, allowPersistent: Bool) -> JSONValue {
    var next = chosen.object
    let id = modelRow["id"].string()
    next["model"] = .string(id)
    let allowed = modelRow["efforts"].array.map { $0.string() }.filter { effort in
        !effort.isEmpty && (effort.lowercased() != "persistent" || allowPersistent)
    }
    let currentEffort = next["effort"]?.string() ?? ""
    if currentEffort.isEmpty || (!allowed.isEmpty && !allowed.contains(currentEffort)) {
        next["effort"] = .string(validDefaultCodexEffort(for: modelRow))
    }
    let tiers = modelRow["service_tiers"].array.map { $0["id"].string() }
    let currentTier = next["service_tier"]?.string() ?? ""
    if !currentTier.isEmpty && !tiers.contains(currentTier) {
        next["service_tier"] = .null
    }
    return .object(next)
}

/// Next-message Codex settings after picking an effort level. Selecting `persistent` sets `mode = "default"` and
/// clears `managed`; selecting any other effort exits `persistent`.
public func codexSettingsSelectingEffort(_ effort: String, from chosen: JSONValue, model: JSONValue?) -> JSONValue {
    var next = chosen.object
    next["effort"] = .string(effort)
    if effort.lowercased() == "persistent" {
        next["mode"] = .string("default")
        next.removeValue(forKey: "managed")
    }
    return .object(next)
}

/// Next-message Codex settings after turning Plan mode on or off. Turning Plan on exits `persistent` back to the
/// model's valid default effort and clears optional `managed`.
public func codexSettingsSelectingPlan(_ on: Bool, from chosen: JSONValue, model: JSONValue?) -> JSONValue {
    var next = chosen.object
    next["mode"] = .string(on ? "plan" : "default")
    if on {
        next.removeValue(forKey: "managed")
        if next["effort"]?.string().lowercased() == "persistent" {
            next["effort"] = .string(validDefaultCodexEffort(for: model))
        }
    }
    return .object(next)
}

/// Next-message Codex settings after toggling Persistent (`∞`) on or off.
public func codexSettingsSelectingPersistent(_ on: Bool, from chosen: JSONValue, model: JSONValue?) -> JSONValue {
    var next = chosen.object
    if on {
        next["effort"] = .string("persistent")
        next["mode"] = .string("default")
        next.removeValue(forKey: "managed")
    } else if next["effort"]?.string().lowercased() == "persistent" {
        next["effort"] = .string(validDefaultCodexEffort(for: model))
    }
    return .object(next)
}

/// Next-message Codex settings after toggling optional background execution (`managed`).
public func codexSettingsSelectingManaged(_ on: Bool, from chosen: JSONValue, model: JSONValue?) -> JSONValue {
    var next = chosen.object
    if on {
        next["managed"] = .bool(true)
        next["mode"] = .string("default")
        if next["effort"]?.string().lowercased() == "persistent" {
            next["effort"] = .string(validDefaultCodexEffort(for: model))
        }
    } else {
        next.removeValue(forKey: "managed")
    }
    return .object(next)
}

/// Evaluates bare slash commands typed into the Codex composer box (`/plan`, `/persistent`, `/goal`,
/// `/goal status|pause|resume|clear`, `/compact`) so mode commands update next-message settings, standalone commands
/// never leak as plain chat text, and `/plan <task>` / `/persistent <task>` / `/goal <task>` proceed as normal sends.
public func codexSlashCommand(_ rawText: String, actions: CodexMobileActions, running: Bool, compacting: Bool,
                              chosen: JSONValue, model: JSONValue?, language: String = Labels.language) -> CodexSlashAction? {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/") else { return nil }
    let parts = trimmed.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
    guard let head = parts.first else { return nil }
    let cmd = normalizedCommandName(String(head))
    let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

    switch cmd {
    case "plan":
        guard actions.canPlan else { return .refuse(CodexActionCopy.modeUnavailable(language: language)) }
        if !rest.isEmpty {
            guard actions.commands.contains("plan") else { return .refuse(CodexActionCopy.modeUnavailable(language: language)) }
            return nil
        }
        if running || compacting { return .refuse(CodexActionCopy.waitBeforeSwitchingMode(language: language)) }
        let next = codexSettingsSelectingPlan(true, from: chosen, model: model)
        return .selectSettings(settings: next, notice: CodexActionCopy.planSelectedNotice(language: language),
                               hint: CodexActionCopy.planInputHint(language: language))
    case "persistent":
        guard rest.isEmpty else {
            if !actions.supportsPersistent { return .refuse(CodexActionCopy.persistentUnsupported(language: language)) }
            return nil
        }
        guard actions.supportsPersistent else { return .refuse(CodexActionCopy.persistentUnsupported(language: language)) }
        if running || compacting { return .refuse(CodexActionCopy.waitBeforeSwitchingMode(language: language)) }
        let next = codexSettingsSelectingPersistent(true, from: chosen, model: model)
        return .selectSettings(settings: next, notice: CodexActionCopy.persistentSelectedNotice(language: language),
                               hint: CodexActionCopy.persistentInputHint(language: language))
    case "goal":
        if rest.isEmpty {
            if actions.mergesGoalWithPersistent {
                if running || compacting { return .refuse(CodexActionCopy.waitBeforeSwitchingMode(language: language)) }
                let next = codexSettingsSelectingPersistent(true, from: chosen, model: model)
                return .selectSettings(settings: next, notice: CodexActionCopy.persistentSelectedNotice(language: language),
                                       hint: CodexActionCopy.persistentInputHint(language: language))
            }
            if actions.supportsGoal {
                if running || compacting { return .refuse(CodexActionCopy.waitBeforeCommand(language: language)) }
                return .runCommand("/goal status")
            }
            return .refuse(CodexActionCopy.goalUnsupported(language: language))
        }
        let sub = rest.lowercased()
        if ["status", "pause", "resume", "clear"].contains(sub) {
            if actions.mergesGoalWithPersistent {
                return .refuse(CodexActionCopy.persistentMergedGoalNote(language: language))
            }
            guard actions.supportsGoal else { return .refuse(CodexActionCopy.goalUnsupported(language: language)) }
            if running || compacting { return .refuse(CodexActionCopy.waitBeforeCommand(language: language)) }
            if sub != "status" && actions.goal == nil {
                return .refuse(CodexActionCopy.noActiveGoal(language: language))
            }
            return .runCommand("/goal " + sub)
        }
        // `/goal <objective>`: starts a real turn when supported.
        if !actions.supportsGoal && !actions.mergesGoalWithPersistent {
            return .refuse(CodexActionCopy.goalUnsupported(language: language))
        }
        return nil
    case "compact":
        guard rest.isEmpty else { return .refuse(CodexActionCopy.compactTakesNoArgs(language: language)) }
        guard actions.supportsCompact else { return .refuse(CodexActionCopy.compactUnsupported(language: language)) }
        if running || compacting { return .refuse(CodexActionCopy.waitBeforeCommand(language: language)) }
        return .runCommand("/compact")
    default:
        return nil
    }
}

/// Bilingual copy for the Codex mobile actions panel, badges, alerts, and notices.
/// Keeps every Chinese literal paired with `english` on the same line so `check-strings.py` passes cleanly.
public enum CodexActionCopy {
    public static func panelTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Mode & Actions" : "模式与操作"
    }

    public static func gearAccessibility(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Mode and actions" : "模式与操作"
    }

    public static func nextTurnSection(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Next message" : "下一条消息"
    }

    public static func planTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan" : "计划"
    }

    public static func planModeTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan mode" : "计划模式"
    }

    public static func planDetail(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan first, then run after you confirm" : "先出计划，你确认后再执行"
    }

    public static func cancelPlanAccessibility(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Cancel Plan mode" : "取消计划模式"
    }

    public static func persistentTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "∞ Persistent" : "∞ 持续模式"
    }

    public static func persistentDetail(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Keep working on long tasks (may use more quota)" : "持续推进长任务，可能增加用量"
    }

    public static func managedTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Background" : "后台执行"
    }

    public static func managedPill(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Background" : "后台"
    }

    public static func managedDetail(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Run the next turn in Teleply background (optional)" : "由遥应在后台运行下一轮，可随时中断（可选）"
    }

    public static func cancelManagedAccessibility(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Cancel background execution" : "取消后台执行"
    }

    public static func turnManagedBadge(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Current turn is running in background" : "本轮正由后台托管运行"
    }

    public static func goalSection(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Goal" : "长任务目标"
    }

    public static func goalStatusLabel(_ status: String, language: String = Labels.language) -> String {
        let english = language.hasPrefix("en")
        switch status.lowercased() {
        case "active": return english ? "Active" : "进行中"
        case "paused": return english ? "Paused" : "已暂停"
        case "complete": return english ? "Completed" : "已完成"
        default: return status
        }
    }

    public static func goalUnknown(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Goal status not read yet" : "尚未读取当前目标状态"
    }

    public static func goalNone(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "No active goal" : "当前没有长任务目标"
    }

    public static func setGoalButton(hasGoal: Bool, language: String = Labels.language) -> String {
        let english = language.hasPrefix("en")
        if hasGoal { return english ? "New Goal" : "设定新目标" }
        return english ? "Set Goal" : "设定目标"
    }

    public static func checkGoalButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Check Status" : "查看目标"
    }

    public static func pauseGoalButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Pause" : "暂停"
    }

    public static func resumeGoalButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Resume" : "继续"
    }

    public static func clearGoalButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Clear" : "清除"
    }

    public static func goalSheetTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Long-Task Goal" : "设定长任务目标"
    }

    public static func goalSheetPlaceholder(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Describe the goal to keep working toward…" : "写下要持续完成的目标…"
    }

    public static func goalSheetNote(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Starts a Goal turn now without clearing your current draft or attachments." : "会以 /goal 发起本轮任务，不会清空输入框里已有的草稿或附件。"
    }

    public static func startGoalButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Start Goal" : "开始目标"
    }

    public static func contextSection(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Context" : "本次上下文"
    }

    public static func compactTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Compact Context" : "压缩上下文"
    }

    public static func compactSubtitle(percent: Int?, status: CompactStatus, language: String = Labels.language) -> String {
        let english = language.hasPrefix("en")
        switch status {
        case .requesting:
            return english ? "Requesting compaction…" : "正在请求压缩上下文…"
        case .compacting:
            return english ? "Compacting context…" : "正在压缩上下文…"
        case .succeeded(let message):
            let note = message.isEmpty ? (english ? "Compaction complete" : "上下文压缩完成") : message
            if let percent { return english ? "\(note) · \(percent)% used" : "\(note) · 当前已用 \(percent)%" }
            return note
        case .unconfirmed(let message):
            return message.isEmpty ? compactUnconfirmed(language: language) : message
        case .idle:
            if let percent { return english ? "\(percent)% used · keeps draft & attachments" : "当前已用 \(percent)% · 保留草稿与附件" }
            return english ? "Summarize earlier messages · keeps draft" : "把较早对话压成摘要，保留草稿与附件"
        }
    }

    public static func compactConfirmTitle(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Compact this conversation?" : "压缩当前对话的上下文？"
    }

    public static func compactConfirmMessage(percent: Int?, language: String = Labels.language) -> String {
        let english = language.hasPrefix("en")
        if let percent {
            return english ? "Context is about \(percent)% used. Earlier messages will be summarized. Your draft, images, and references will stay intact." : "当前上下文已用约 \(percent)%，将把较早的对话压成摘要。输入框里的草稿、图片和引用都会保留。"
        }
        return english ? "Earlier messages in this conversation will be summarized. Your draft, images, and references will stay intact." : "将把当前对话较早的内容压成摘要。输入框里的草稿、图片和引用都会保留。"
    }

    public static func compactConfirmButton(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Compact" : "开始压缩"
    }

    public static func compactUnconfirmed(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Compaction unconfirmed — not resent automatically" : "压缩结果待确认，不会自动重发"
    }

    public static func commandUnconfirmed(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Command unconfirmed — not resent automatically" : "操作结果待确认，不会自动重发"
    }

    public static func idleOnlyHint(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Available when this conversation is idle" : "等当前轮次结束后可操作"
    }

    public static func loadingActions(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Checking supported actions…" : "正在读取当前可用操作…"
    }

    public static func noActionsAvailable(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "No extra actions are available on this computer right now." : "当前电脑暂不提供额外的快捷操作。"
    }

    public static func planSelectedNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan mode set for next message" : "下一条将使用计划模式"
    }

    public static func planCancelledNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan mode turned off" : "已取消计划模式"
    }

    public static func planInputHint(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Describe what to plan…" : "说明需要规划或调整的内容…"
    }

    public static func persistentSelectedNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "∞ Persistent set for next message" : "下一条将使用持续模式（∞）"
    }

    public static func persistentCancelledNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Persistent turned off" : "已退出持续模式"
    }

    public static func persistentInputHint(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Describe the task to keep pushing forward…" : "输入要持续推进的任务…"
    }

    public static func managedSelectedNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Next message will run in background" : "下一条将由后台执行"
    }

    public static func managedCancelledNotice(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Background execution turned off" : "已取消后台执行"
    }

    public static func modeUnavailable(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Plan mode isn’t available on this conversation right now." : "当前对话暂不支持切换计划模式。"
    }

    public static func persistentUnsupported(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "The current model doesn’t support Persistent." : "当前模型不支持持续模式（Persistent）。"
    }

    public static func goalUnsupported(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Goal isn’t supported on this conversation right now." : "当前对话暂不支持长任务目标（/goal）。"
    }

    public static func compactUnsupported(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Context compaction isn’t supported on this conversation right now." : "当前对话暂不支持压缩上下文。"
    }

    public static func compactTakesNoArgs(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "/compact doesn’t take extra words." : "Codex 的 /compact 不接受参数，请单独执行。"
    }

    public static func waitBeforeSwitchingMode(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Wait for the current turn to finish before switching modes." : "请等本轮结束后再切换模式。"
    }

    public static func waitBeforeCommand(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Wait for the current turn to finish before running this action." : "请等当前轮次结束后再执行这个操作。"
    }

    public static func persistentMergedGoalNote(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "This model uses ∞ Persistent directly instead of separate goal controls." : "当前模型已将长任务合并为持续模式（∞），无需单独管理目标。"
    }

    public static func noActiveGoal(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "There is no active goal to update." : "当前没有可操作的目标。"
    }

    public static func cancel(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Cancel" : "取消"
    }

    public static func close(language: String = Labels.language) -> String {
        let english = language.hasPrefix("en"); return english ? "Close" : "关闭"
    }
}
