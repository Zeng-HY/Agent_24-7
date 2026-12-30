import Foundation

/// The names the assistants give their levels of thinking, from little to much.
private let levelOrder: [Set<String>] = [
    ["", "auto", "automatic", "default"], ["off", "none"], ["minimal"], ["low"], ["medium"], ["high"],
    ["xhigh", "extra", "extra_high", "extra-high"], ["max"], ["ultra"], ["persistent"]
]

/// Levels from little to much, the way every bar and menu shows them, whatever order the computer names them in (Antigravity
/// says high, medium, low). A list with names not known here keeps its own order, and is only turned round as a whole when
/// the known ones among them run downwards.
public func lowFirst<Level>(_ levels: [Level], id: (Level) -> String) -> [Level] {
    let ranks = levels.map { level -> Int? in
        let name = id(level).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return levelOrder.firstIndex { $0.contains(name) }
    }
    let known = ranks.compactMap { $0 }
    if known.count == levels.count {
        // The place in the list decides between equals: sorted(by:) alone does not promise to leave them where they were.
        return levels.indices.sorted { known[$0] == known[$1] ? $0 < $1 : known[$0] < known[$1] }.map { levels[$0] }
    }
    var steps: [Int] = []
    for rank in known where !steps.contains(rank) { steps.append(rank) }
    let falls = steps.count > 1 && zip(steps, steps.dropFirst()).allSatisfy { $0 > $1 }
    return falls ? levels.reversed() : levels
}

/// What it may do by itself goes from little to much as well: a choice that needs a second tap stands at the far end, wherever
/// the computer names it (Antigravity names it first).
public func riskyLast<Choice>(_ choices: [Choice], risky: (Choice) -> Bool) -> [Choice] {
    choices.filter { !risky($0) } + choices.filter(risky)
}
