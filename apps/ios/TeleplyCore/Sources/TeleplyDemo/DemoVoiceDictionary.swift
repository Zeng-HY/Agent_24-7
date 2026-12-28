import Foundation
import TeleplyModel

/// In-memory backing for the demo computer's settings and recognition hints.
struct DemoVoiceDictionary {
    var text = "遥应 # 产品名\nTeleply\n易迈 # 公司名"
    private var learned: [JSONValue] = [["heard": "教员", "typed": "焦元", "count": 2, "last": 2]]
    private var dismissed: Set<String> = []

    init() {}

    private var lines: [Substring] { text.split(whereSeparator: { $0.isNewline }) }
    private func entry(_ line: Substring) -> VoiceTerm? {
        VoiceTerm(line: String(line), categories: VoiceDictionary.standardCategories)
    }
    private var entries: [VoiceTerm] { lines.compactMap(entry) }

    private var suggestions: [JSONValue] {
        let known = Set(entries.map(\.word)).union(dismissed)
        var counts: [String: Int] = [:]
        for pair in learned { counts[pair["typed"].string(), default: 0] += pair["count"].int() }
        return counts.keys.sorted().compactMap { word in
            let count = counts[word] ?? 0
            guard count >= 2, !known.contains(word) else { return nil }
            return ["word": .string(word), "count": .number(Double(count))]
        }
    }

    var snapshot: JSONValue {
        ["version": 2, "text": .string(text), "count": .number(Double(entries.count)),
         "categories": .array(VoiceDictionary.standardCategories.map { .string($0) }),
         "entries": .array(entries.map(\.json)), "learned": .array(learned), "suggest": .array(suggestions)]
    }

    mutating func change(_ route: String, _ body: JSONValue) -> (Int, JSONValue) {
        switch route {
        case "/api/voice/terms":
            text = body["text"].string()
        case "/api/voice/terms/learn":
            let heard = body["heard"].string()
            let typed = body["typed"].string()
            if body["dismiss"].bool() {
                dismissed.insert(typed)
            } else {
                guard !heard.isEmpty, !typed.isEmpty, heard != typed, heard.count <= 12, typed.count <= 12 else {
                    return (400, ["error": "修改片段无效"])
                }
                let index = learned.firstIndex { $0["heard"].string() == heard && $0["typed"].string() == typed }
                let count = index.map { learned.remove(at: $0)["count"].int() + 1 } ?? 1
                learned.insert(["heard": .string(heard), "typed": .string(typed), "count": .number(Double(count)),
                                "last": .number(Date().timeIntervalSince1970.rounded(.down))], at: 0)
                if learned.count > 200 { learned.removeLast() }
            }
            return (200, ["ok": true, "suggest": .bool(suggestions.contains { $0["word"].string() == typed })])
        case "/api/voice/terms/entry":
            let term = VoiceTerm(body)
            let old = body["old"].string()
            if let error = term.validation(existing: entries, old: old, categories: VoiceDictionary.standardCategories) {
                return (400, ["error": .string(error)])
            }
            var line = term.word
            if !term.wrong.isEmpty { line += " = " + term.wrong.joined(separator: ", ") }
            if !term.reading.isEmpty { line += " @" + term.reading }
            let description = [term.category, term.note].filter { !$0.isEmpty }.joined(separator: "，")
            if !description.isEmpty { line += " # " + description }
            if old.isEmpty {
                if let last = text.last, !last.isNewline { text += "\n" }
                text += line
            } else {
                guard let existing = lines.first(where: { entry($0)?.word == old }) else { return (400, ["error": "词条不存在"]) }
                text.replaceSubrange(existing.startIndex..<existing.endIndex, with: line)
            }
        case "/api/voice/terms/remove":
            if let line = lines.first(where: { entry($0)?.word == body["word"].string() }) {
                let end = line.endIndex < text.endIndex ? text.index(after: line.endIndex) : line.endIndex
                text.removeSubrange(line.startIndex..<end)
            }
        default:
            return (404, [:])
        }
        return (200, snapshot)
    }
}
