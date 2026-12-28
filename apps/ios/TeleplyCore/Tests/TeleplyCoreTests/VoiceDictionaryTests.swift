import Foundation
import Testing
@testable import TeleplyModel

struct VoiceDictionaryTests {
    private func dictionary(_ entries: [VoiceTerm], pairs: [JSONValue] = []) -> VoiceDictionary {
        VoiceDictionary(["version": 2, "text": "", "entries": .array(entries.map(\.json)), "learned": .array(pairs)])
    }

    private let pair: JSONValue = ["heard": "教员", "typed": "焦元", "count": 2, "last": 12]
    private let fixture = VoiceTerm(word: "重庆", category: "地名", note: "多音字", wrong: ["重亲"], reading: "chong qing")

    @Test func parsesV2AndRecognisesBothKindsOfOlderReply() throws {
        let reply: JSONValue = ["version": 2, "text": "重庆 @chong qing # 地名，多音字", "count": 1, "categories": ["地名"],
                                "entries": .array([fixture.json]), "learned": .array([pair]),
                                "suggest": [["word": "焦元", "count": 2]]]
        let terms = VoiceDictionary(try JSONValue.parse(reply.encoded()))
        #expect(terms.structured)
        #expect(terms.categories == ["地名"])
        #expect(terms.entries == [fixture])
        #expect(terms.learned.map(\.json) == [pair])
        #expect(terms.suggestions.first?.word == "焦元")
        #expect(terms.suggestions.first?.count == 2)
        #expect(VoiceDictionary(["version": 2, "entries": []]).structured)
        let old: [JSONValue] = [["text": "易迈", "count": 1], ["text": "易迈", "version": 2],
                                ["text": "易迈", "entries": []], ["version": 2, "entries": .null, "text": "易迈"]]
        for reply in old {
            let legacy = VoiceDictionary(reply)
            #expect(!legacy.structured)
            let start = try JSONValue.parse(legacy.startFrame(fields: ["type": "start"]))
            #expect(start["terms"] == ["易迈"])
            #expect(!start.has("dictionary"))
        }
    }

    @Test func startKeepsRelatedThenLearnedThenOtherEntriesAndTheCountLimits() throws {
        let others = (0..<320).map { VoiceTerm(word: String($0)) }
        let terms = dictionary(others + [VoiceTerm(word: "焦元"), fixture], pairs: [pair])
        let fields: [String: JSONValue] = ["type": "start", "existing": "前文", "folder": "重庆", "tidy": true, "terms": ["旧"]]
        let frame = try terms.startFrame(fields: fields)
        let start = try JSONValue.parse(frame)
        let words = start["dictionary"]["entries"].array.map { $0["word"].string() }
        #expect(frame.count <= 24 * 1024)
        #expect(!start.has("terms"))
        #expect(start["existing"] == "前文")
        #expect(words.count == 300)
        #expect(Array(words.prefix(3)) == ["重庆", "焦元", "0"])
        #expect(start["dictionary"]["entries"][0] == fixture.json)
        #expect(start["dictionary"]["learned"] == .array([pair]))

        let many: [JSONValue] = (0..<110).map { i in
            ["heard": "误", "typed": .string("词\(i)"), "count": 2, "last": .number(Double(i))]
        }
        let pairs = try JSONValue.parse(dictionary([], pairs: many).startFrame(fields: ["title": "词0"]))["dictionary"]["learned"].array
        #expect(pairs.count == 100)
        #expect(pairs[0] == many[0])
        #expect(pairs[1] == many[109])
    }

    @Test func countsTheWholeEncodedFrameIncludingEscapesAndCommas() throws {
        let large = String(repeating: "弦\"\\\n", count: 10)
        let others = (0..<320).map { VoiceTerm(word: "词\($0)", note: large, wrong: [large]) }
        let terms = dictionary(others + [VoiceTerm(word: "焦元"), fixture], pairs: [pair])
        let fields: [String: JSONValue] = ["type": "start", "folder": "重庆", "existing": .string(String(repeating: "前", count: 400))]
        let data = try terms.startFrame(fields: fields)
        let start = try JSONValue.parse(data)
        let entries = start["dictionary"]["entries"].array
        #expect(start["existing"] == fields["existing"])
        #expect(data.count <= 24 * 1024)
        #expect(entries.count > 2 && entries.count < 300)
        #expect(entries[0] == fixture.json)
        #expect(entries[1]["word"] == "焦元")
        #expect(entries[2] == others[0].json)
        #expect(start["dictionary"]["learned"] == .array([pair]))
        let nextCost = try others[entries.count - 2].json.encoded().count + 1
        #expect(data.count + nextCost > 24 * 1024)

        let one = dictionary([fixture])
        let base = try one.startFrame(fields: ["type": "start", "existing": ""])
        let padding = String(repeating: "x", count: 24 * 1024 - base.count)
        let exact = try one.startFrame(fields: ["type": "start", "existing": .string(padding)])
        #expect(exact.count == 24 * 1024)
        #expect(try JSONValue.parse(exact)["dictionary"]["entries"] == .array([fixture.json]))
        let over = try one.startFrame(fields: ["type": "start", "existing": .string(padding + "x")])
        #expect(try JSONValue.parse(over)["dictionary"]["entries"] == [])
        let oversize = try one.startFrame(fields: ["type": "start", "title": .string(String(repeating: large, count: 1_000))])
        #expect(oversize.count <= 24 * 1024)
        #expect(try JSONValue.parse(oversize)["type"] == "start")
    }

    @Test func aTightBudgetKeepsTheContextWordThenTheLearnedWord() throws {
        let corrected = VoiceTerm(word: "焦元")
        let terms = dictionary([VoiceTerm(word: "其他词"), corrected, fixture], pairs: [pair])
        for expected in [[fixture], [fixture, corrected]] {
            let fields: [String: JSONValue] = ["type": "start", "folder": "重庆", "existing": ""]
            var wanted = fields
            wanted["dictionary"] = ["entries": .array(expected.map(\.json)), "learned": []]
            let padding = 24 * 1024 - (try JSONValue.object(wanted).encoded().count)
            var padded = fields
            padded["existing"] = .string(String(repeating: "x", count: padding))
            let frame = try terms.startFrame(fields: padded)
            let snapshot = try JSONValue.parse(frame)["dictionary"]
            #expect(frame.count == 24 * 1024)
            #expect(snapshot["entries"] == .array(expected.map(\.json)))
            #expect(snapshot["learned"] == [])
        }
    }

    @Test func selectsOnlySpellingsWithContextAndRecentCorrectionsFirst() {
        let words = (0..<120).map { VoiceTerm(word: "词\($0)") }
        let terms = dictionary(words + [VoiceTerm(word: "易迈"), fixture, VoiceTerm(word: "焦元")],
                               pairs: [pair, ["heard": "柳南", "typed": "柳楠", "count": 2, "last": 99]])
        let hints = terms.contextualStrings(title: "易迈", folder: "重庆")
        #expect(hints.count == 100 && Set(hints).count == 100)
        #expect(Array(hints.prefix(5)) == ["易迈", "重庆", "柳楠", "焦元", "词0"])
        #expect(!hints.contains("教员") && !hints.contains("重亲") && !hints.contains("chong qing"))
    }

    @Test func legacyStartKeepsRawLinesButPhoneHintsUseOnlySpellings() throws {
        let lines = ["# 注释", "宇岩桥 = 园桥 # 公司名", "重庆 @chong qing # 地名"] + (0..<80).map { "词\($0)" }
        let terms = VoiceDictionary(["text": .string(lines.joined(separator: "\n"))])
        let hints = terms.contextualStrings(title: "重庆", folder: "")
        #expect(Array(hints.prefix(2)) == ["重庆", "宇岩桥"])
        let start = try JSONValue.parse(terms.startFrame(fields: ["type": "start"]))
        #expect(start["terms"].array.map { $0.string() } == Array(lines.prefix(60)))
        #expect(!start.has("dictionary"))
    }

    @Test func validatesSpellingRenameAndOptionalFieldLimits() {
        func problem(_ term: VoiceTerm, old: String? = nil) -> String? {
            term.validation(existing: [fixture], old: old, categories: VoiceDictionary.standardCategories)
        }
        #expect(problem(fixture) != nil)
        #expect(problem(fixture, old: fixture.word) == nil)
        #expect(problem(VoiceTerm(word: "易迈"), old: fixture.word) == nil)
        for word in ["", "  ", "甲=乙", "甲#乙", "甲@乙", "甲\n乙", String(repeating: "甲", count: 61)] {
            #expect(problem(VoiceTerm(word: word)) != nil)
        }
        let limit = String(repeating: "甲", count: 30)
        let valid = VoiceTerm(word: "柳楠", category: "人名", note: String(repeating: "乙", count: 40),
                              wrong: [limit], reading: String(repeating: "a", count: 60))
        #expect(problem(valid) == nil)
        var term = valid
        term.note += "乙"
        #expect(problem(term) != nil)
        term = valid
        term.wrong = [limit + "甲"]
        #expect(problem(term) != nil)
        term.wrong = Array(repeating: "甲", count: 11)
        #expect(problem(term) != nil)
        term = valid
        term.reading += "a"
        #expect(problem(term) != nil)
        term.reading = "liu2"
        #expect(problem(term) != nil)
    }

    @Test func readsFixesOnComputerRepliesAndBothCloudResults() {
        let fixes: JSONValue = [["from": "义卖", "to": "易迈"], ["unexpected": true]]
        let parsed = VoiceFix.parse(["fixes": fixes])
        #expect(parsed.map(\.from) == ["义卖"] && parsed.map(\.to) == ["易迈"])
        #expect(CloudVoiceMessage(["type": "final", "text": "易迈", "fixes": fixes]) == .final("易迈", seconds: 0, left: 0, fixes: parsed))
        #expect(CloudVoiceMessage(["type": "tidy", "text": "易迈", "fixes": fixes]) == .tidy("易迈", seconds: 0, fixes: parsed))
        #expect(CloudVoiceMessage(["type": "final", "text": "学校下周有义卖"]) == .final("学校下周有义卖", seconds: 0, left: 0))
    }
}
