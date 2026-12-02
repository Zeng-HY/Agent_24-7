import Foundation

/// Offsets are Characters, just like VoicePlacement. Only the dictated baseline is retained.
public struct VoiceDraftSpan: Equatable, Sendable {
    public let baseline: String
    var range: Range<Int>

    public init(_ placement: VoicePlacement) {
        baseline = placement.text
        range = placement.at..<(placement.at + placement.text.count)
    }

    public func shifted(by offset: Int) -> Self {
        var moved = self
        moved.range = (range.lowerBound + offset)..<(range.upperBound + offset)
        return moved
    }

    public func overlaps(_ other: Self) -> Bool { range.overlaps(other.range) }

    /// Follow a single text-field edit. A change straddling a boundary has no reliable attribution.
    public static func updating(_ spans: [Self], from old: String, to new: String) -> [Self] {
        guard !spans.isEmpty, old != new else { return spans }
        guard !new.isEmpty else { return [] }
        let before = Array(old)
        let after = Array(new)
        let prefix = zip(before, after).prefix(while: { $0.0 == $0.1 }).count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
            .prefix(while: { $0.0 == $0.1 }).count
        let end = before.count - suffix
        let delta = after.count - before.count
        return spans.compactMap { span in
            var next = span
            let lo = span.range.lowerBound
            let hi = span.range.upperBound
            guard lo >= 0, hi <= before.count else { return nil }
            if end <= lo {
                next.range = (lo + delta)..<(hi + delta)
            } else if prefix >= hi {
                return span
            } else if prefix >= lo && end <= hi && hi + delta > lo {
                next.range = lo..<(hi + delta)
            } else {
                return nil
            }
            return next
        }
    }

    public static func corrections(_ spans: [Self], sent: String) -> [VoiceCorrection] {
        guard !spans.isEmpty else { return [] }
        let chars = Array(sent)
        var result: [VoiceCorrection] = []
        for span in spans {
            guard span.range.lowerBound >= 0, span.range.upperBound <= chars.count else { continue }
            let words = Array(chars[span.range])
            let hasContext = chars[..<span.range.lowerBound].contains { $0.isLetter || $0.isNumber }
                || chars[span.range.upperBound...].contains { $0.isLetter || $0.isNumber }
            for pair in VoiceCorrection.compare(Array(span.baseline), words, hasContext: hasContext) where !result.contains(pair) {
                result.append(pair)
                if result.count == 3 { return result }
            }
        }
        return result
    }
}

public struct VoiceCorrection: Equatable, Sendable {
    public let heard: String
    public let typed: String

    public var body: JSONValue { ["heard": .string(heard), "typed": .string(typed)] }

    /// Bounded shortest edit path. Long unchanged stretches cost a scan, wholesale rewrites stop after
    /// 72 insertions/deletions (three substitutions of up to 12 characters on each side).
    private static func matches(_ a: [Character], _ b: [Character]) -> [(Int, Int)]? {
        let limit = 72
        guard abs(a.count - b.count) <= limit else { return nil }
        let origin = limit + 1
        var frontier = Array(repeating: 0, count: 2 * origin + 1)
        var history: [[Int]] = []
        for distance in 0...min(limit, a.count + b.count) {
            history.append(frontier)
            for diagonal in stride(from: -distance, through: distance, by: 2) {
                let k = origin + diagonal
                let down = diagonal == -distance || (diagonal != distance && frontier[k - 1] < frontier[k + 1])
                var x = down ? frontier[k + 1] : frontier[k - 1] + 1
                var y = x - diagonal
                while x < a.count && y < b.count && a[x] == b[y] {
                    x += 1
                    y += 1
                }
                frontier[k] = x
                if x == a.count && y == b.count {
                    var aligned: [(Int, Int)] = []
                    for d in stride(from: distance, through: 0, by: -1) {
                        let prior = history[d]
                        let diag = x - y
                        let index = origin + diag
                        let inserted = diag == -d || (diag != d && prior[index - 1] < prior[index + 1])
                        let previous = inserted ? diag + 1 : diag - 1
                        let previousX = prior[origin + previous]
                        let previousY = previousX - previous
                        while x > previousX && y > previousY {
                            x -= 1
                            y -= 1
                            aligned.append((x, y))
                        }
                        x = previousX
                        y = previousY
                    }
                    return Array(aligned.reversed())
                }
            }
        }
        return nil
    }

    fileprivate static func compare(_ a: [Character], _ b: [Character], hasContext: Bool) -> [Self] {
        func significant(_ c: Character) -> Bool { !c.isWhitespace && !c.isPunctuation }
        guard a != b, !a.isEmpty, !b.isEmpty else { return [] }
        let heardLetters = a.filter(significant)
        let typedLetters = b.filter(significant)
        guard heardLetters != typedLetters, let aligned = matches(a, b) else { return [] }
        let kept = aligned.filter { significant(a[$0.0]) }.count
        let length = max(heardLetters.count, typedLetters.count)
        // A lone short name can be dictated into an otherwise typed message. With no outside
        // context, such a replacement would disclose the entire message, so leave it out.
        if kept == 0, hasContext, length <= 4, !heardLetters.isEmpty, !typedLetters.isEmpty,
           a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter) {
            return [Self(heard: String(a), typed: String(b))]
        }
        guard (kept >= 2 && kept * 2 >= length) || (kept == 1 && length <= 3) else { return [] }
        var result: [Self] = []
        var startA = 0
        var startB = 0
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        for (endA, endB) in aligned + [(a.count, b.count)] {
            if endA > startA && endB > startB {
                let heard = String(a[startA..<endA]).trimmingCharacters(in: edges)
                let typed = String(b[startB..<endB]).trimmingCharacters(in: edges)
                if (1...12).contains(heard.count), (1...12).contains(typed.count),
                   heard.filter(significant) != typed.filter(significant) {
                    result.append(Self(heard: heard, typed: typed))
                }
            }
            startA = endA + 1
            startB = endB + 1
        }
        return result
    }
}
