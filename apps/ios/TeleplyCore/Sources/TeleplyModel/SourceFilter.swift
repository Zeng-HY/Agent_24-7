/// 只看哪几家: which assistants the list on the left shows. Nothing lit, or all of them, means everything.
public struct SourceFilter: Equatable, Sendable {
    /// What was tapped. An assistant that is missing for a while keeps its place in here.
    public private(set) var chosen: Set<String>
    /// The assistants that can be tapped now, in the order they are shown.
    public private(set) var apps: [String]

    public init(chosen: Set<String> = [], apps: [String] = []) {
        self.chosen = chosen
        self.apps = apps
    }

    public mutating func offer(_ apps: [String]) { self.apps = apps }

    /// The lit marks. Empty means that everything is shown: nobody was tapped, or everybody was.
    public var lit: Set<String> {
        let here = chosen.intersection(apps)
        return here.count == apps.count ? [] : here
    }

    /// Something is left out.
    public var on: Bool { !lit.isEmpty }
    /// The only one shown; a new conversation begins with it.
    public var single: String? { lit.count == 1 ? lit.first : nil }

    public func allows(_ app: String) -> Bool { lit.isEmpty || lit.contains(app) }

    /// The first tap shows only this one, the next ones add to it, and a tap on a lit one takes it away.
    public mutating func tap(_ app: String) {
        guard apps.contains(app) else { return }
        var next = lit
        if !next.insert(app).inserted { next.remove(app) }
        chosen = next.count == apps.count ? [] : next
    }

    public mutating func clear() { chosen = [] }
}
