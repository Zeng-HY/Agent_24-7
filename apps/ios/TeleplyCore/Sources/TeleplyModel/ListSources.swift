import Foundation

/// Pure helpers for the conversation list's multi-assistant source filter (`"all"` or up to 8 comma-joined agent ids).

/// Splits a list source string into assistant ids: `"all"` or empty returns `[]`.
public func listSourceIDs(_ source: String) -> [String] {
    guard !source.isEmpty, source != "all" else { return [] }
    return source.split(separator: ",").map(String.init)
}

/// Whether [source] is legal for `/api/chats` (`"all"`, or 1 to 8 non-empty legal agent ids joined by commas).
public func isValidListSource(_ source: String) -> Bool {
    if source == "all" { return true }
    guard !source.isEmpty else { return false }
    let parts = source.split(separator: ",", omittingEmptySubsequences: false)
    guard (1...8).contains(parts.count) else { return false }
    return parts.allSatisfy { !$0.isEmpty && isValidAgentId(String($0)) }
}

/// Deduplicates [ids], orders those in [known] first by [known]'s order and the rest in their original order;
/// returns `"all"` when empty or when [known] is non-empty and the resulting set equals [known]'s set.
public func joinedListSource(_ ids: [String], known: [String]) -> String {
    var seen = Set<String>()
    var unique: [String] = []
    for id in ids where !id.isEmpty && seen.insert(id).inserted {
        unique.append(id)
    }
    guard !unique.isEmpty else { return "all" }
    let uniqueSet = Set(unique)
    let knownSet = Set(known)
    if !knownSet.isEmpty && uniqueSet == knownSet { return "all" }
    var ordered: [String] = []
    var placed = Set<String>()
    for id in known where uniqueSet.contains(id) && placed.insert(id).inserted {
        ordered.append(id)
    }
    for id in unique where placed.insert(id).inserted {
        ordered.append(id)
    }
    return ordered.joined(separator: ",")
}

/// Next list source when [tapped] is pressed from [current].
public func toggledListSource(current: String, tapped: String, known: [String], multi: Bool) -> String {
    if tapped == "all" { return "all" }
    if !multi { return tapped }
    let ids = listSourceIDs(current)
    if ids.isEmpty { return tapped }
    var next = ids
    if next.contains(tapped) {
        next.removeAll { $0 == tapped }
    } else {
        next.append(tapped)
    }
    return joinedListSource(next, known: known)
}

/// Fits a saved or carried [source] to one computer's [known] apps and multi-select capability.
public func fittedListSource(_ source: String, known: [String]?, multi: Bool) -> String {
    let ids = listSourceIDs(source)
    guard !ids.isEmpty else { return "all" }
    guard let known else { return multi ? source : ids[0] }
    let knownSet = Set(known)
    let kept = ids.filter { knownSet.contains($0) }
    guard !kept.isEmpty else { return "all" }
    if !multi { return kept[0] }
    return joinedListSource(kept, known: known)
}

/// Whether a `/api/agents` reply says this computer supports comma-joined multi-assistant filtering.
public func parseListApps(_ json: JSONValue) -> Bool {
    json["list_apps"].string() == "multi"
}
