import Foundation

public struct MathSlot: Sendable, Equatable {
    public let tex: String
    public let display: Bool
    public let block: Bool
    public let raw: String

    public init(tex: String, display: Bool, block: Bool, raw: String) {
        self.tex = tex
        self.display = display
        self.block = block
        self.raw = raw
    }
}

public struct ExtractedMath: Sendable, Equatable {
    public let text: String
    public let slots: [MathSlot]

    public init(text: String, slots: [MathSlot]) {
        self.text = text
        self.slots = slots
    }
}

public let mathTokenPrefix = "TPMATHSLOT"
public let mathTokenSuffix = "END"

private func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
}

public func isMathLike(_ tex: String) -> Bool {
    let t = tex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !t.contains("`") else { return false }
    if matches(t, #"\\[A-Za-z]|[\^_=+\-<>|0-9]|^[A-Za-zα-ωΑ-Ω][0-9']*$"#) { return true }
    return t.count <= 40 && matches(t, #"^[A-Za-z(][A-Za-z0-9()\[\],.!/*' ]*$"#)
        && matches(t, #"[()!/]"#) && !matches(t, #"[A-Za-z]{4,}|[A-Za-z] +[A-Za-z]"#)
        && !t.hasSuffix("/") && t.filter { $0 == "(" }.count == t.filter { $0 == ")" }.count
}

private let linePrefix = #"^[ \t]*(?:>[ \t]?)*[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?"#

private func fence(_ line: String) -> String? {
    let rest = line.replacingOccurrences(of: linePrefix, with: "", options: .regularExpression)
    guard let ch = rest.first, ch == "`" || ch == "~" else { return nil }
    let marks = rest.prefix { $0 == ch }
    guard marks.count >= 3, ch != "`" || !rest.dropFirst(marks.count).contains(ch) else { return nil }
    return String(marks)
}

private func displayTex(_ body: String, prefix: String, maxLines: Int) -> String? {
    guard !body.contains("`") else { return nil }
    var lines = body.components(separatedBy: "\n")
    guard maxLines == 0 || lines.count <= maxLines else { return nil }
    for line in lines.dropFirst().dropLast() {
        if matches(line, #"^[ \t>]*$"#) || fence(line) != nil { return nil }
    }
    if prefix.contains(">") {
        for index in lines.indices.dropFirst() {
            lines[index] = lines[index].replacingOccurrences(of: #"^[ \t]*(?:>[ \t]?)+"#, with: "", options: .regularExpression)
        }
    }
    let tex = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return tex.utf16.count <= 4000 && isMathLike(tex) ? tex : nil
}

public func extractMath(_ src: String) -> ExtractedMath {
    extractMath(src, protectingUnclosedDelimiters: false)
}

func extractMath(_ src: String, protectingUnclosedDelimiters: Bool) -> ExtractedMath {
    guard src.contains("$") || src.contains(#"\("#) || src.contains(#"\["#) else {
        return ExtractedMath(text: src, slots: [])
    }
    let chars = Array(src.utf16)
    let n = chars.count
    func slice(_ a: Int, _ b: Int) -> String { String(decoding: chars[a..<b], as: UTF16.self) }
    func at(_ p: Int) -> UInt16 { (0..<n).contains(p) ? chars[p] : 0 }
    func lineEnd(_ p: Int) -> Int { chars[p...].firstIndex(of: 10) ?? n }
    func findPair(_ x: UInt16, _ y: UInt16, from p: Int) -> Int? {
        chars[p...].indices.first { chars[$0] == x && at($0 + 1) == y }
    }
    func word(_ c: UInt16) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c)
    }
    func space(_ c: UInt16) -> Bool {
        UnicodeScalar(c).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }
    var slots: [MathSlot] = []
    var out = "", i = 0, copied = 0
    func put(_ end: Int, _ tex: String, display: Bool = false, block: Bool = false) {
        out += slice(copied, i)
        let token = "\(mathTokenPrefix)\(slots.count)\(mathTokenSuffix)"
        out += block ? "\n\n\(token)\n\n" : token
        slots.append(MathSlot(tex: tex, display: display, block: block, raw: slice(i, end)))
        i = end
        copied = end
    }
    while i < n {
        if i == 0 || at(i - 1) == 10 {
            let end = lineEnd(i)
            if let marks = fence(slice(i, end)) {
                i = min(end + 1, n)
                while i < n {
                    let next = lineEnd(i)
                    let line = slice(i, next)
                    i = min(next + 1, n)
                    if matches(line, "^[ \\t>]*" + marks + String(marks.prefix(1)) + "*[ \\t]*$") { break }
                }
                continue
            }
        }
        let current = at(i), next = at(i + 1), prev = at(i - 1)
        if current == 96 {
            let start = i
            while at(i) == 96 { i += 1 }
            let count = i - start
            var j = i
            while j < n {
                if at(j) != 96 { j += 1; continue }
                let open = j
                while at(j) == 96 { j += 1 }
                if j - open >= count { i = open + count; break }
            }
            continue
        }
        if current == 92 && next == 36 { i += 2; continue }
        if current == 92 && next == 91, let close = findPair(92, 93, from: i + 2) {
            let head = slice(chars[..<i].lastIndex(of: 10).map { $0 + 1 } ?? 0, i)
            if matches(head, linePrefix + "$"), matches(slice(close + 2, lineEnd(close)), #"^[ \t]*$"#),
               let tex = displayTex(slice(i + 2, close), prefix: head, maxLines: 60) {
                put(close + 2, tex, display: true, block: head.isEmpty)
                continue
            }
        }
        if current == 92 && next == 40 && !word(prev) && prev != 95 && prev != 92,
           let close = findPair(92, 41, from: i + 2), close < lineEnd(i) {
            let tex = slice(i + 2, close).trimmingCharacters(in: .whitespacesAndNewlines)
            if isMathLike(tex) { put(close + 2, tex); continue }
        }
        // CommonMark consumes a backslash before punctuation. Keep unmatched opening
        // marks visible in the reader while the public extraction result stays verbatim.
        if protectingUnclosedDelimiters && current == 92 && (next == 91 || next == 40) {
            let close = findPair(92, next == 91 ? 93 : 41, from: i + 2)
            if close == nil || (next == 40 && (close ?? n) >= lineEnd(i)) {
                out += slice(copied, i) + "\\"
                copied = i
            }
        }
        if current == 36 && next == 36 {
            if let close = findPair(36, 36, from: i + 2), close > i + 2 {
                let start = chars[..<i].lastIndex(of: 10).map { $0 + 1 } ?? 0
                let line = slice(start, lineEnd(i))
                let prefix = line.range(of: linePrefix, options: .regularExpression).map { String(line[$0]) } ?? ""
                if let tex = displayTex(slice(i + 2, close), prefix: prefix, maxLines: 0) {
                    put(close + 2, tex, display: true, block: prefix.isEmpty && !line.hasPrefix("|"))
                    continue
                }
            }
            i += 2
            continue
        }
        if current == 36 && !word(prev) && prev != 36 && prev != 92 && i + 1 < n && !space(next) {
            var j = i + 1
            while j < n && at(j) != 10 && at(j) != 96 {
                if at(j) == 92 { j += 2; continue }
                if at(j) == 36 { break }
                j += 1
            }
            if at(j) == 36, j > i + 1, j - i - 1 <= 300, !space(at(j - 1)), at(j - 1) != 92,
               !word(at(j + 1)), ![36, 40, 123].contains(at(j + 1)) {
                let tex = slice(i + 1, j)
                if isMathLike(tex) { put(j + 1, tex); continue }
            }
        }
        i += 1
    }
    return ExtractedMath(text: out + slice(copied, n), slots: slots)
}

private let tokenPattern = try! NSRegularExpression(pattern: mathTokenPrefix + #"([0-9]+)"# + mathTokenSuffix)

public func splitMathText(_ text: String, slots: [MathSlot]) -> [(text: String, slot: MathSlot?)] {
    guard !slots.isEmpty, text.contains(mathTokenPrefix) else { return [(text, nil)] }
    var parts: [(String, MathSlot?)] = []
    let source = text as NSString
    var start = 0
    for match in tokenPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
        guard let id = Int(source.substring(with: match.range(at: 1))), slots.indices.contains(id) else { continue }
        if start < match.range.location {
            parts.append((source.substring(with: NSRange(location: start, length: match.range.location - start)), nil))
        }
        parts.append((slots[id].raw, slots[id]))
        start = NSMaxRange(match.range)
    }
    if start < source.length { parts.append((source.substring(from: start), nil)) }
    return parts
}

public func restoreMathTokens(_ text: String, slots: [MathSlot]) -> String {
    splitMathText(text, slots: slots).map { $0.text }.joined()
}
