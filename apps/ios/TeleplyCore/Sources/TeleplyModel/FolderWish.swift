import Foundation

/*
 * Where a new conversation will work (Android NewFolders.kt): one row with the chosen folder's name, a card with all of them,
 * and the rules for a folder that is wanted before it is known which of the computer's it is.
 */

/// The same folder, however its path is written.
public func folderPlace(_ path: String) -> String {
    trimmedPath(path).lowercased()
}

/// The last part of a path, whatever its slashes.
public func folderTail(_ path: String) -> String {
    let path = trimmedPath(path)
    return path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
}

private func trimmedPath(_ path: String) -> String {
    var path = path.replacingOccurrences(of: "\\", with: "/")
    while path.hasSuffix("/") { path.removeLast() }
    return path
}

private func same(_ a: String, _ b: String) -> Bool {
    a.lowercased() == b.lowercased()
}

/// These two only work in folders of their own, whatever else there is on the computer.
public func ownFolders(_ app: String) -> Bool {
    app == "deepseek" || app == "antigravity"
}

/// A folder somebody wants a new conversation in, while it is not known which of the computer's that is: the list on the left
/// knows its projects by their names, and another assistant may keep the same one elsewhere. [places]: where its conversations
/// work, the likeliest first. An empty [name] is the default folder.
public struct FolderWish: Sendable, Equatable {
    public var name: String
    public var places: [String]
    /// Named by hand: it is to be made where it is not there yet.
    public var make: Bool
    /// The question may come up by itself. Not when only the assistant was changed, or the folder of the last time has gone.
    public var ask: Bool
    /// It is not among the computer's folders: the panel asks what to do.
    public var missing: Bool

    public init(_ name: String, places: [String] = [], make: Bool = false, ask: Bool = false, missing: Bool = false) {
        self.name = name
        self.places = places
        self.make = make
        self.ask = ask
        self.missing = missing
    }

    /// What a heading of the list on the left stands for; a project without a name goes by its path there.
    public static func project(_ project: String, places: [String]) -> FolderWish {
        var known: Set<String> = []
        let own = project.contains("/") || project.contains("\\") ? [project] : []
        return FolderWish(folderTail(project), places: (own + places).filter { known.insert(folderPlace($0)).inserted }, ask: true)
    }

    /// The one of the computer's folders that is meant: of several with its name the one its conversations work in, else by
    /// its place.
    public func among(_ rows: [JSONValue]) -> String? {
        let offered = rows.map { (path: $0["path"].string(), label: $0["name"].string()) }
            .filter { !$0.path.trimmingCharacters(in: .whitespaces).isEmpty }
        let named = offered.filter { same($0.label, name) || same(folderTail($0.path), name) }
        let here = places.map(folderPlace)
        for place in here {
            if let known = named.first(where: { (place + "/").hasPrefix(folderPlace($0.path) + "/") }) { return known.path }
        }
        if let first = named.first { return first.path }
        for place in here {
            if let there = offered.first(where: { folderPlace($0.path) == place }) { return there.path }
        }
        return nil
    }

    /// Its place as its own conversations tell it, good enough until the computer has listed its folders.
    public func likely() -> String? {
        places.first { same(folderTail($0), name) && !folderPlace($0).contains("/worktrees/") }
    }
}

/// A folder the computer offers. [parent]: the folder it lies in, said only where another one of the list has the same name.
public struct NewFolder: Sendable, Equatable, Identifiable {
    public var path: String
    public var name: String
    public var parent: String
    public var id: String { folderPlace(path) }

    public init(path: String, name: String, parent: String = "") {
        self.path = path
        self.name = name
        self.parent = parent
    }
}

/// The card's list: first the folders used from this phone ([recent]), then those the newest conversations work in ([newest],
/// a path or a name each), then the computer's order. A folder one conversation has for itself stays out unless it is [chosen].
public func newFolders(_ rows: [JSONValue], recent: [String] = [], newest: [String] = [], chosen: String = "") -> [NewFolder] {
    let here = folderPlace(chosen)
    var known: Set<String> = []
    var all: [NewFolder] = []
    for row in rows {
        let path = row["path"].string()
        guard !path.trimmingCharacters(in: .whitespaces).isEmpty, known.insert(folderPlace(path)).inserted,
              !row["own"].bool() || folderPlace(path) == here else { continue }
        let name = row["name"].string()
        all.append(NewFolder(path: path, name: name.isEmpty ? folderTail(path) : name))
    }
    if !here.isEmpty, !all.contains(where: { $0.id == here }) { all.insert(NewFolder(path: chosen, name: folderTail(chosen)), at: 0) }
    let names = Dictionary(grouping: all) { $0.name.lowercased() }
    var turn: [String: Int] = [:]
    for place in (recent + newest).map(folderPlace) where turn[place] == nil { turn[place] = turn.count }
    let listed = all.map { folder -> NewFolder in
        guard (names[folder.name.lowercased()]?.count ?? 0) > 1 else { return folder }
        var folder = folder
        let parts = folder.id.split(separator: "/")
        folder.parent = parts.count > 1 ? String(parts[parts.count - 2]) : ""
        return folder
    }
    let turns = listed.map { turn[$0.id] ?? turn[$0.name.lowercased()] ?? Int.max }
    return listed.indices.sorted { turns[$0] == turns[$1] ? $0 < $1 : turns[$0] < turns[$1] }.map { listed[$0] }
}

extension DeskBook {
    /// Where the newest conversations work, one entry each: the path where the computer says it, else the project's name.
    public var places: [String] {
        list.sorted { $0.at > $1.at }.compactMap { row in
            guard let item = row.items.first else { return nil }
            let path = live[item.key]?.cwd ?? ""
            let place = path.isEmpty ? item.folder : path
            return place.isEmpty ? nil : place
        }
    }
}

extension [NewFolder] {
    /// By the name; only when no name has [words], by the whole path.
    public func find(_ words: String) -> [NewFolder] {
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return self }
        let named = filter { $0.name.range(of: said, options: .caseInsensitive) != nil }
        let place = folderPlace(said)
        return named.isEmpty && !place.isEmpty ? filter { $0.id.contains(place) } : named
    }
}
