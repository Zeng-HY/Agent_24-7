import Foundation

public struct VoiceTerm: Equatable, Sendable {
    public var word: String
    public var category: String
    public var note: String
    public var wrong: [String]
    public var reading: String

    public init(word: String, category: String = "", note: String = "", wrong: [String] = [], reading: String = "") {
        self.word = word
        self.category = category
        self.note = note
        self.wrong = wrong
        self.reading = reading
    }

    public init(_ value: JSONValue) {
        self.init(word: value["word"].string(), category: value["category"].string(), note: value["note"].string(),
                  wrong: value["wrong"].array.map { $0.string() }, reading: value["reading"].string())
    }

    public var json: JSONValue {
        ["word": .string(word), "category": .string(category), "note": .string(note),
         "wrong": .array(wrong.map { .string($0) }), "reading": .string(reading)]
    }

    public func validation(existing: [VoiceTerm], old: String?, categories: [String]) -> String? {
        if word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写正确写法" }
        if word.count > 60 || word.contains(where: { $0.isNewline || "=#@".contains($0) }) {
            return "写法最多 60 个字，不能含 =、#、@ 或换行"
        }
        if existing.contains(where: { $0.word == word && $0.word != old }) { return "词典里已有这个写法" }
        if !category.isEmpty && !categories.contains(category) { return "请选择词典中的类别" }
        if note.count > 40 { return "补充说明最多 40 个字" }
        if wrong.count > 10 || wrong.contains(where: { $0.isEmpty || $0.count > 30 }) {
            return "常错写法最多 10 个，每个最多 30 个字"
        }
        if reading.count > 60 || !reading.allSatisfy({ $0 == " " || ($0.isASCII && $0.isLetter) }) {
            return "读音只能填字母和空格，最多 60 个字"
        }
        return nil
    }

    // The demo edits individual lines. This also extracts clean hints from a legacy computer's text.
    public init?(line: String, categories: [String]) {
        func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        var fields = clean(line)
        guard !fields.isEmpty, !fields.hasPrefix("#") else { return nil }
        var category = ""
        var note = ""
        if let marker = fields.range(of: " #") {
            note = clean(String(fields[marker.upperBound...]))
            fields = String(fields[..<marker.lowerBound])
            let parts = note.split(separator: "，", maxSplits: 1, omittingEmptySubsequences: false)
            if let first = parts.first, categories.contains(clean(String(first))) {
                category = clean(String(first))
                note = parts.count == 2 ? clean(String(parts[1])) : ""
            }
        }
        var reading = ""
        if let at = fields.firstIndex(of: "@") {
            reading = clean(String(fields[fields.index(after: at)...]))
            fields = String(fields[..<at])
        }
        let parts = fields.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first, !clean(String(first)).isEmpty else { return nil }
        let wrong = parts.count == 2 ? parts[1].split(whereSeparator: { $0 == "," || $0 == "，" }).map { clean(String($0)) } : []
        self.init(word: clean(String(first)), category: category, note: note, wrong: wrong, reading: reading)
    }
}

public struct VoiceLearnedPair: Sendable, Equatable {
    public let heard: String
    public let typed: String
    public let count: Int
    public let last: Double

    public init(_ value: JSONValue) {
        heard = value["heard"].string()
        typed = value["typed"].string()
        count = value["count"].int()
        last = value["last"].double()
    }

    var json: JSONValue {
        ["heard": .string(heard), "typed": .string(typed), "count": .number(Double(count)), "last": .number(last)]
    }
}

public struct VoiceSuggestion: Sendable, Equatable {
    public let word: String
    public let count: Int
}

public struct VoiceDictionary: Sendable, Equatable {
    public static let standardCategories = ["人名", "公司名", "产品名", "专业术语", "地名", "其他"]
    public let text: String
    public let structured: Bool
    public let categories: [String]
    public let entries: [VoiceTerm]
    public let learned: [VoiceLearnedPair]
    public let suggestions: [VoiceSuggestion]

    public init(_ reply: JSONValue) {
        text = reply["text"].string()
        categories = Self.standardCategories.filter { category in
            !reply.has("categories") || reply["categories"].array.contains(.string(category))
        }
        if reply["version"] == 2, case .array(let values) = reply["entries"] {
            structured = true
            entries = values.map { VoiceTerm($0) }.filter { !$0.word.isEmpty }
            learned = reply["learned"].array.map(VoiceLearnedPair.init)
                .filter { !$0.heard.isEmpty && !$0.typed.isEmpty }.sorted { $0.last > $1.last }
            suggestions = reply["suggest"].array.map { VoiceSuggestion(word: $0["word"].string(), count: $0["count"].int()) }
        } else {
            structured = false
            entries = text.split(whereSeparator: { $0.isNewline }).compactMap { VoiceTerm(line: String($0), categories: Self.standardCategories) }
            learned = []
            suggestions = []
        }
    }

    private func mentions(_ word: String, title: String, folder: String) -> Bool {
        !word.isEmpty && (title.localizedCaseInsensitiveContains(word) || folder.localizedCaseInsensitiveContains(word))
    }

    public func contextualStrings(title: String, folder: String) -> [String] {
        let words = entries.map(\.word)
        let corrected = learned.map(\.typed)
        let related = (words + corrected).filter { mentions($0, title: title, folder: folder) }
        var seen = Set<String>()
        var hints: [String] = []
        for word in related + corrected + words where seen.insert(word).inserted {
            hints.append(word)
            if hints.count == 100 { break }
        }
        return hints
    }

    /// Sizes are the UTF-8 wire encoding, including the existing draft context, JSON escaping and array commas.
    public func startFrame(fields: [String: JSONValue]) throws -> Data {
        let limit = 24 * 1024
        var frame = fields
        let title = frame["title"]?.string() ?? ""
        let folder = frame["folder"]?.string() ?? ""
        frame.removeValue(forKey: "terms")
        frame.removeValue(forKey: "dictionary")
        if structured { frame["dictionary"] = ["entries": [], "learned": []] } else { frame["terms"] = [] }
        var remaining = limit - (try JSONValue.object(frame).encoded().count)
        // Unusually large metadata alone can fill the frame (one Character can have many UTF-8 bytes).
        for key in ["folder", "title", "existing", "app"] where remaining < 0 {
            guard let value = frame[key] else { continue }
            let budget = max(0, (try value.encoded().count) - 2 + remaining)
            let characters = Array(value.string())
            func clipped(_ length: Int) -> JSONValue {
                let kept = key == "existing" ? characters.suffix(length) : characters.prefix(length)
                return .string(String(kept))
            }
            var low = 0
            var high = min(characters.count, budget)
            while low < high {
                let mid = (low + high + 1) / 2
                if try clipped(mid).encoded().count <= budget + 2 { low = mid } else { high = mid - 1 }
            }
            frame[key] = clipped(low)
            remaining = limit - (try JSONValue.object(frame).encoded().count)
        }
        func append(_ value: JSONValue, to items: inout [JSONValue]) throws {
            let cost = (try value.encoded().count) + (items.isEmpty ? 0 : 1)
            if cost <= remaining {
                items.append(value)
                remaining -= cost
            }
        }
        if structured {
            let involved = Set(learned.flatMap { [$0.typed, $0.heard] })
            var related: [VoiceTerm] = []
            var corrected: [VoiceTerm] = []
            var others: [VoiceTerm] = []
            for term in entries {
                if mentions(term.word, title: title, folder: folder) { related.append(term) }
                else if involved.contains(term.word) { corrected.append(term) }
                else { others.append(term) }
            }
            var terms: [JSONValue] = []
            var pairs: [JSONValue] = []
            for term in related.prefix(300) { try append(term.json, to: &terms) }
            var relatedPairs: [VoiceLearnedPair] = []
            var otherPairs: [VoiceLearnedPair] = []
            for pair in learned {
                if mentions(pair.typed, title: title, folder: folder) || mentions(pair.heard, title: title, folder: folder) {
                    relatedPairs.append(pair)
                } else {
                    otherPairs.append(pair)
                }
            }
            for pair in relatedPairs.prefix(100) { try append(pair.json, to: &pairs) }
            for term in corrected.prefix(300 - terms.count) { try append(term.json, to: &terms) }
            for pair in otherPairs.prefix(100 - pairs.count) { try append(pair.json, to: &pairs) }
            for term in others.prefix(300 - terms.count) { try append(term.json, to: &terms) }
            frame["dictionary"] = ["entries": .array(terms), "learned": .array(pairs)]
        } else {
            var lines: [JSONValue] = []
            for line in text.split(whereSeparator: { $0.isNewline }).prefix(60) {
                try append(.string(String(line)), to: &lines)
            }
            frame["terms"] = .array(lines)
        }
        let data = try JSONValue.object(frame).encoded()
        guard data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        return data
    }
}
