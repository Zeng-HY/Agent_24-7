import TeleplyModel

/// What the model row and the gold bar show, on the main page and in the panel alike. A plain value: the main page keeps the
/// last one while the workspace belongs to an open conversation.
public struct NewPick: Equatable, Sendable {
    public private(set) var app = ""
    /// The model's name. Empty: this assistant has no models to show.
    public private(set) var title = ""
    /// The levels in the phone's language, the weakest first, and 一直做 behind them where the computer offers it.
    public private(set) var names: [String] = []
    /// How many of [names] are levels.
    public private(set) var levels = 0
    /// The one in use. Nil: the computer has not said which.
    public private(set) var selected: Int?
    public private(set) var fast = false
    public private(set) var offersFast = false
    /// It was there the last time, and the computer has not said so again yet: shown, and not to be tapped.
    public private(set) var expectsFast = false
    /// There are models to choose from.
    public private(set) var choosable = false
    /// Stays the same as long as the bar is the same bar: assistant, model and names.
    public private(set) var rail: [String] = []

    public init() {}

    init(_ options: NewChatOptions) {
        let rows = options.efforts
        let goal = !rows.isEmpty && options.offers("goal") ? [Labels.pick("一直做", english: "Goal")] : []
        app = options.app
        title = options.modelTitle
        names = rows.map { row in
            let id = row["id"].string(), label = row["label"].string(or: id)
            if options.app == "claude" { return claudeEffortLabel(label) }
            return options.app == "codex" ? effortName(id) : label
        } + goal
        levels = rows.count
        selected = options.mode == "goal" && !goal.isEmpty ? names.count - 1 : rows.firstIndex { $0["id"].string() == options.effort }
        fast = options.fast
        offersFast = options.offersFast
        expectsFast = options.expectsFast
        choosable = !options.models.isEmpty
        rail = [options.app, options.model["id"].string()] + rows.map { $0["id"].string() } + names
    }

    /// The word beside the model's name, for the level under the finger ([index]) or the one in use.
    public func level(at index: Int? = nil) -> String {
        guard let at = index ?? selected, names.indices.contains(at) else { return levels == 0 ? "" : Labels.pick("默认", english: "Default") }
        return names[at]
    }

    public func goal(at index: Int? = nil) -> Bool { names.count > levels && (index ?? selected) == names.count - 1 }
}

extension WorkspaceModel {
    public var newPick: NewPick { NewPick(newOptions) }

    /// The gold bar was let go at [index] of [NewPick.names].
    public func pickNewLevel(_ index: Int) {
        let rows = newOptions.efforts
        if rows.indices.contains(index) { selectNewEffort(rows[index]) }
        else if index == rows.count, newOptions.mode != "goal" { toggleNewMode("goal") }
    }
}
