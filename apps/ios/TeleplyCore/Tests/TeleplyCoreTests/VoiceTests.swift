import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// Where voice's words go and how audio is packed (Android Voice.kt placeDictation, pcmBytes, wavBytes).
struct VoiceTextTests {
    @Test func decibelRangeAndDisplayLevel() {
        #expect(voiceDecibels(Array(repeating: 0, count: 64)) == -100)
        let square: [Int16] = (0..<64).map { $0 % 8 < 4 ? 32767 : -32767 }
        #expect(abs(voiceDecibels(square)) < 0.001)
        for amplitude: Int16 in [33, 328, 3277] {
            let samples = Array(repeating: amplitude, count: 64)
            let db = Float(20 * log10(Double(amplitude) / 32768))
            #expect(abs(voiceDecibels(samples) - db) < 0.01)
            #expect(abs(voiceLevel(samples) - min(1, max(0, (db + 55) / 40))) < 0.001)
        }
    }

    @Test func shortProTranscript() {
        let sentence = "现在还不能确定是不是这台设备本身的问题"
        let phone = String(String(repeating: sentence, count: 5).prefix(85))
        #expect(phone.count == 85)
        #expect(proTranscriptMissesWords(phone: phone, pro: String(phone.prefix(25))))
        #expect(!proTranscriptMissesWords(phone: phone, pro: String(phone.prefix(70))))
        #expect(!proTranscriptMissesWords(phone: String(phone.prefix(10)), pro: ""))
        #expect(proTranscriptMissesWords(phone: String(phone.prefix(20)), pro: ""))
        let mixed = "AbCd EfGh, 1234! IjKl MnOp"
        #expect(!proTranscriptMissesWords(phone: mixed, pro: "abcd EFGH 1234 ij"))
        #expect(proTranscriptMissesWords(phone: mixed, pro: "abcd EFGH 1234 i..."))
    }

    @Test func wordsGoWhereTheCursorWasWithTheRightGap() {
        #expect(placeDictation("", "你好", start: 0).draft == "你好")
        #expect(placeDictation("先说", "后说", start: 2).draft == "先说后说")
        #expect(placeDictation("hello", "world", start: 5).draft == "hello world")
        #expect(placeDictation("ab", "第一行\n第二行", start: 2).draft == "ab\n第一行\n第二行")
        let replaced = placeDictation("一二三四", "X", start: 1, end: 3)
        #expect(replaced.draft == "一X四")
        #expect(replaced.at == 1)
        #expect(placeDictation("abc", "d", start: 99).draft == "abc d")
    }

    @Test func tidyingSwapsOnlyWordsStillThereAsTheyWere() throws {
        let placed = placeDictation("开头", "好的帮我", start: 2)
        let tidied = try #require(swapDictation(placed.draft, placed, with: "好的，帮我。"))
        #expect(tidied.draft == "开头好的，帮我。")
        #expect(swapDictation("开头改了别的", placed, with: "x") == nil)
        let undone = try #require(swapDictation(tidied.draft, tidied, with: placed.raw))
        #expect(undone.draft == placed.draft)
    }

    @Test func audioIsLittleEndianPCMInAWaveFile() {
        #expect(pcmBytes([1, -2]) == Data([0x01, 0x00, 0xFE, 0xFF]))
        let wave = wavBytes([0, 0, 0])
        #expect(wave.count == 44 + 6)
        #expect(String(decoding: wave.prefix(4), as: UTF8.self) == "RIFF")
        #expect(wave[24] == 0x80 && wave[25] == 0x3E)
        #expect(voiceLevel([Int16](repeating: 0, count: 64)) == 0)
        #expect(voiceLevel([Int16](repeating: 20_000, count: 64)) > 0.9)
    }
}

/// iOS's own recogniser starts afresh after a pause, and its answers then hold only the new words (Apple developer
/// forums 731761, 762952): what was said before the pause stays (11-24, on an iPad).
struct HeardStretchesTests {
    func hear(_ answers: String...) -> HeardStretches {
        var heard = HeardStretches()
        for answer in answers { heard.take(answer) }
        return heard
    }

    @Test func wordsBeforeAPauseStayWhenTheRecogniserStartsAfresh() {
        var heard = HeardStretches()
        for answer in ["今", "今天", "今天天气", "今天天气很好"] { heard.take(answer) }
        heard.take("今天天气很好", closes: true)  // the stretch's last answer carries metadata
        for answer in ["我", "我们去", "我们去公园"] { heard.take(answer) }
        #expect(heard.text == "今天天气很好我们去公园")
        // shown as the settled words, then the open stretch in grey
        #expect(heard.settled == "今天天气很好")
        #expect(String(heard.text.dropFirst(heard.settled.count)) == "我们去公园")
        // after ✓ the final answer holds the last stretch only, or no words at all
        heard.take("我们去公园。", closes: true)
        heard.take("")
        #expect(heard.text == "今天天气很好我们去公园。")
    }

    @Test func aFreshStartIsSeenWithoutTheClosingMarkToo() {
        // the words fall back to the first of the new ones (a log on the forum: 105 segments, then 1)
        #expect(hear("今天天气很好", "我", "我们去公园").text == "今天天气很好我们去公园")
        // an answer with no words in between
        #expect(hear("好的", "", "那我们走吧").text == "好的那我们走吧")
        // the new words start after the open stretch ended
        var heard = HeardStretches()
        heard.take("好的", start: 0.4, end: 0.9)
        heard.take("那我们走吧", start: 3.1, end: 4.2)
        #expect(heard.text == "好的那我们走吧")
    }

    @Test func aNewStretchMayStartWithTheSameWords() {
        var heard = HeardStretches()
        heard.take("我们走吧")
        heard.take("我们走吧", closes: true)
        heard.take("我们")
        heard.take("我们明天再说")
        #expect(heard.text == "我们走吧我们明天再说")
        #expect(heard.earlier == ["我们走吧"])
    }

    @Test func revisionsReplaceOnlyTheirOwnStretch() {
        #expect(hear("是的", "实际上", "实际上我们").text == "实际上我们")
        #expect(hear("今天天气很好", "今天天气真好我们").text == "今天天气真好我们")
        #expect(hear("一二三", "123").text == "123")
        // a recogniser that keeps everything, closing marks and all, is not written twice
        var heard = HeardStretches()
        heard.take("今天天气很好")
        heard.take("今天天气很好。", closes: true)
        heard.take("今天天气很好。我们")
        heard.take("今天天气很好。我们去公园。", closes: true)
        #expect(heard.text == "今天天气很好。我们去公园。")
        #expect(heard.earlier.isEmpty)
    }

    @Test func wordsHeardAgainAreTakenBackNotDoubled() {
        // all of it once more in the final answer
        var heard = HeardStretches()
        heard.take("今天天气很好")
        heard.take("今天天气很好", closes: true)
        heard.take("我们去公园")
        heard.take("今天天气很好。我们去公园。", closes: true)
        #expect(heard.text == "今天天气很好。我们去公园。")
        // a revision first taken for new words
        #expect(hear("我们走吧", "我们", "我们走吧好").text == "我们走吧好")
        // answers without words change nothing
        #expect(hear("今天天气很好", "。", " ").text == "今天天气很好")
    }

    @Test func stretchesJoinLikeTheComputersRecogniser() {
        var heard = HeardStretches()
        heard.take("hello there")
        heard.take("Hello there.", closes: true)
        heard.take("How")
        heard.take("How are you")
        #expect(heard.text == "Hello there. How are you")
        #expect(joinStretches(["v1.2", "ok", "好的", "OK", " ", "了"]) == "v1.2 ok好的OK了")
    }
}

/// How the phone's voice goes with the computer in use (handoff iOS 语音 §2.1): its own recogniser hears it as you
/// talk, or its cloud recogniser transcribes the recording after the phone has shown its own words.
struct VoiceRouteTests {
    private func answer(local: JSONValue = .null, cloudReady: Bool) -> JSONValue {
        .object(["local": local, "cloud": .object(["ready": .bool(cloudReady)])])
    }

    @Test func theComputersOwnRecogniserKeepsTheComputerFlow() {
        #expect(voiceRoute(status: answer(local: .object(["ready": .bool(true)]), cloudReady: false)) == .computer)
        #expect(voiceRoute(status: answer(local: .object(["ready": .bool(false), "loading": .bool(true)]), cloudReady: false)) == .computer)
    }

    @Test func aComputerThatOnlyTranscribesComesAfterThePhonesWords() {
        let loadingError = JSONValue.object(["ready": .bool(false), "loading": .bool(false), "error": .string("No module named 'numpy'")])
        #expect(voiceRoute(status: answer(local: loadingError, cloudReady: true)) == .phoneThenComputer)
        #expect(voiceRoute(status: answer(local: loadingError, cloudReady: false)) == .phone)
        #expect(voiceRoute(status: answer(cloudReady: true)) == .phoneThenComputer)
    }
}

/// Words that moved are found again, but only when the box holds them exactly once (handoff iOS 语音 §2.4).
struct MovedDictationTests {
    @Test func wordsAreSwappedInPlaceWhenTheyHaveNotMoved() {
        let placed = placeDictation("开头", "好的帮我", start: 2)
        #expect(swapDictation(placed.draft, placed, with: "好的，帮我。")?.draft == "开头好的，帮我。")
    }

    @Test func wordsAreFoundAgainAfterTextIsAddedBeforeThem() throws {
        let placed = VoicePlacement(at: 0, text: "好的帮我", raw: "好的帮我", draft: "好的帮我")
        let moved = try #require(swapDictation("先说：好的帮我", placed, with: "好的，帮我。"))
        #expect(moved.draft == "先说：好的，帮我。")
        #expect(moved.at == 3)
        #expect(moved.raw == "好的帮我")
    }

    @Test func wordsFoundTwiceOrNotAtAllAreLeftAlone() {
        let placed = VoicePlacement(at: 0, text: "好的帮我", raw: "好的帮我", draft: "x好的帮我x好的帮我")
        #expect(swapDictation("x好的帮我x好的帮我", placed, with: "改") == nil)
        #expect(swapDictation("x好的帮了", placed, with: "改") == nil)
    }
}

/// Voice and notifications through the demo computer (Android ReaderUiScenarios voice and ntfy cases, Bark here).
@MainActor
struct VoiceAndNotifyTests {
    func demoConversation() async -> AppModel {
        let model = makeApp()
        model.openDemo()
        model.login(name: "x", password: "y")
        await model.settle()
        model.select(model.account!.devices[0])
        await model.settle()
        model.open(model.chats.first { $0.title == "原生阅读示例" }!)
        await model.settle()
        await model.conversation.settle()
        return model
    }

    @Test func theComputersRecogniserHearsPiecesThenTheSentenceAndTidies() async throws {
        let model = await demoConversation()
        #expect(await model.voiceAvailable())
        let start = try await model.voiceCall("voice/stream/start", query: [("tidy", "1")])
        let sid = start["sid"].string()
        #expect(!sid.isEmpty)
        let piece = try await model.voiceCall("voice/stream/chunk", query: [("sid", sid)], audio: pcmBytes([Int16](repeating: 0, count: 4_000)))
        #expect(piece["final"].string() == "好的")
        let text = try await model.voiceCall("voice/stream/end", query: [("sid", sid)])["text"].string()
        let key = try #require(model.conversation.key)
        model.conversation.edit("请")
        let placed = try #require(model.conversation.insertVoice(key, text, start: 1))
        #expect(model.conversation.draft == "请好的帮我把发布说明里的升级步骤补上")
        let tidy = try await model.deviceCall("voice/tidy", body: ["text": .string(placed.raw)])["text"].string()
        _ = model.conversation.swapVoice(key, placed, with: tidy)
        #expect(model.conversation.draft == "请好的，帮我把发布说明里的升级步骤补上。")
        var other = key
        other.chat = "another"
        #expect(model.conversation.insertVoice(other, "x", start: 0) == nil)
    }

    @Test func barkIsSavedTriedAndTurnedOff() async throws {
        let model = await demoConversation()
        #expect(try await model.deviceCall("notify")["configured"].bool() == false)
        let saved = try await model.deviceCall("notify", body: ["address": "https://api.day.app/fixture/"])
        #expect(saved["text"].string() == "本地示例：已保存，刚推了一条")
        let state = try await model.deviceCall("notify")
        #expect(state["configured"].bool() && state["server"].string() == "api.day.app")
        #expect(try await model.deviceCall("notify/test", body: ["channel": "bark"])["text"].string() == "本地示例：刚推了一条，看看手机")
        #expect(try await model.deviceCall("notify")["recent"].array.count == 2)
        _ = try await model.deviceCall("notify", body: ["address": ""])
        #expect(try await model.deviceCall("notify")["configured"].bool() == false)
    }

    @Test func theVoiceDictionaryIsKeptOnTheComputer() async throws {
        let model = await demoConversation()
        #expect(try await model.deviceCall("voice/terms")["count"].int64() == 3)
        let saved = try await model.deviceCall("voice/terms", body: ["text": "遥应\n中转"])
        #expect(saved["count"].int64() == 2)
        #expect(try await model.deviceCall("voice/terms")["text"].string() == "遥应\n中转")
    }

    @Test func demoFormWritesRawEditsAndSuggestionsShareOneDictionary() async throws {
        let model = await demoConversation()
        let initial = try await model.loadVoiceDictionary()
        #expect(initial.structured && initial.suggestions.first?.word == "焦元")
        let original = "# 示例\n易迈 # 公司名\n\n# 保留这行\n"
        _ = try await model.loadVoiceDictionary(body: ["text": .string(original)])
        let added = try await model.loadVoiceDictionary("voice/terms/entry",
            body: ["word": "重庆", "reading": "chong qing", "category": "地名", "note": "", "wrong": [], "old": ""])
        #expect(added.text == original + "重庆 @chong qing # 地名")
        let renamed = try await model.loadVoiceDictionary("voice/terms/entry",
            body: ["word": "宇岩桥", "category": "公司名", "note": "翻译公司", "wrong": ["园桥"], "reading": "", "old": "易迈"])
        #expect(renamed.text == "# 示例\n宇岩桥 = 园桥 # 公司名，翻译公司\n\n# 保留这行\n重庆 @chong qing # 地名")
        let removed = try await model.loadVoiceDictionary("voice/terms/remove", body: ["word": "宇岩桥"])
        #expect(removed.entries.map(\.word) == ["重庆"])
        let dismissed = try await model.loadVoiceDictionary("voice/terms/learn", body: ["heard": "教员", "typed": "焦元", "dismiss": true])
        #expect(dismissed.suggestions.isEmpty)
        for i in 1...2 {
            let reply = try await model.deviceCall("voice/terms/learn", body: ["heard": "流南", "typed": "柳楠"])
            #expect(reply["ok"].bool() && reply["suggest"].bool() == (i == 2))
        }
        let updated = try await model.loadVoiceDictionary()
        #expect(updated.learned.first?.count == 2)
        #expect(updated.suggestions.map(\.word) == ["柳楠"])
        #expect(model.voiceDictionary == updated)
    }

    @Test func sendingAnEditedDictationLearnsTheUsersChangeAfterTheAutomaticSwap() async throws {
        let model = await demoConversation()
        _ = try await model.loadVoiceDictionary()
        let chat = model.conversation
        let key = try #require(chat.key)
        chat.edit("前文")
        let phone = try #require(chat.insertVoice(key, "明天见教员", start: chat.draft.count))
        _ = try #require(chat.swapVoice(key, phone, with: "明天去见教员"))
        chat.edit("前文明天去见焦元")
        chat.send()
        await chat.settleSends()

        // Learning has its own request and never holds up the message or its receipt.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        var dictionary = try await model.loadVoiceDictionary()
        while dictionary.learned.first?.count != 3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            dictionary = try await model.loadVoiceDictionary()
        }
        #expect(dictionary.learned.count == 1)
        #expect(dictionary.learned.first?.heard == "教员")
        #expect(dictionary.learned.first?.typed == "焦元")
        #expect(dictionary.learned.first?.count == 3)
    }
}
