import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState
import TeleplyDemo

private struct VoicePassTransport: RelayTransport {
    func send(_ request: RelayRequest) async throws -> RelayResponse {
        guard request.url.path.hasSuffix("/account/voice-pass") else { throw URLError(.unsupportedURL) }
        return .json(#"{"pass":"fixture","exp":600,"url":"wss://voice.invalid/socket"}"#)
    }
}

struct CloudVoiceTests {
    @Test func readyOffersResume() {
        #expect(CloudVoiceMessage(["type": "ready", "left_s": 17, "max_rec_s": 300, "resume": 1]) == .ready(left: 17, maxRecording: 300, resumes: true))
        #expect(CloudVoiceMessage(["type": "ready", "left_s": 17, "max_rec_s": 300]) == .ready(left: 17, maxRecording: 300, resumes: false))
    }

    @Test func resumeFrame() throws {
        let resume = try #require(cloudResume(parts: [0: "a", 1: "b", 3: "d"], seconds: [3.33, 25, 4.44, 5]))
        #expect(resume.next == 2)
        #expect(resume.frame == .object(["type": .string("resume"), "parts": .array([.string("a"), .string("b")]), "seconds": .number(28.3)]))
        #expect(cloudResume(parts: [1: "b"], seconds: [3, 3]) == nil)
        #expect(cloudResume(parts: [:], seconds: []) == nil)
        #expect(cloudResume(parts: [0: "a", 1: "b"], seconds: [3])?.next == 1)
        var many: [Int: String] = [:]
        for seq in 0..<130 { many[seq] = "x" }
        #expect(cloudResume(parts: many, seconds: Array(repeating: 2, count: 130))?.next == 120)
        let long = try #require(cloudResume(parts: [0: String(repeating: "字", count: 2500)], seconds: [25]))
        #expect(long.frame["parts"].array.first?.string().count == 2000)
    }

    @Test func reconnectDelays() {
        #expect([0, 1, 2, 3, 4, 5, 9].map { cloudReconnectDelay(attempt: $0) }
                == [.seconds(1), .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(10), .seconds(10)])
    }

    @Test func softSpeechKept() {
        // 5 dB over the background, under the speech line (floor + 6), above −62 dBFS: kept as soft speech.
        var stream = VoiceSegmenter()
        var seed: UInt32 = 42
        var samples = noise(-60, windows: 10, seed: &seed)
        samples += noise(-55, windows: 25, seed: &seed)
        samples += noise(-60, windows: 10, seed: &seed)
        let cuts = stream.feed(samples)
        let tail = stream.finish()
        let stats = stream.endStats(sent: cuts.count)
        #expect(cuts == [0..<(42 * voiceRate / 10)])
        #expect(tail == nil)
        #expect(stats["speech"] == 0)
        #expect(stats["kept_snd"] == 1)
        #expect(stats["dropped"] == 1)
    }

    @Test func faintSoundStillDropped() {
        // The same 5 dB, but under −62 dBFS: not sound, dropped as before.
        var stream = VoiceSegmenter()
        var seed: UInt32 = 42
        var samples = noise(-72, windows: 10, seed: &seed)
        samples += noise(-67, windows: 25, seed: &seed)
        samples += noise(-72, windows: 10, seed: &seed)
        let cuts = stream.feed(samples)
        let tail = stream.finish()
        let stats = stream.endStats(sent: cuts.count)
        #expect(cuts.isEmpty)
        #expect(tail == nil)
        #expect(stats["kept_snd"] == 0)
        #expect(stats["dropped"] == 2)
    }

    @Test func phoneRecognizerFollowsProLanguage() {
        #expect(phoneRecognizerLanguage(for: "When I try to say something the whole service seems to break down") == "en-US")
        #expect(phoneRecognizerLanguage(for: "我说话的时候网络断了，整个服务好像就崩了") == "zh-CN")
        #expect(phoneRecognizerLanguage(for: "把 Codex 和 Claude 的 settings 都改一下 then run the tests again") == nil)
        #expect(phoneRecognizerLanguage(for: "Run the tests") == nil)
        #expect(phoneRecognizerLanguage(for: "") == nil)
    }

    @Test func releaseDeadline() {
        let press = ContinuousClock.now
        #expect(voiceReleaseDeadline(pressed: press, released: press.advanced(by: .milliseconds(100))) == press.advanced(by: .seconds(3)))
        #expect(voiceReleaseDeadline(pressed: press, released: press.advanced(by: .seconds(10))) == press.advanced(by: .milliseconds(12500)))
    }

    @MainActor @Test func enablingVoiceRenewsPassAndWarmsHost() async throws {
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: VoicePassTransport(), demo: { DemoTransport() }, now: { 0 }))
        let previous = model.useComputerVoice
        defer {
            model.resetVoicePass()
            if previous { model.useComputerVoice = previous }
        }
        if previous { model.useComputerVoice = false }
        var warmed: [String] = []
        model.warmVoiceServer = { warmed.append($0.absoluteString) }
        model.account = Account(devices: [], state: ["plan": "pro", "pro_until": 900])
        #expect(model.cachedVoicePass == nil)
        model.voiceEnabled = true
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while model.cachedVoicePass == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.cachedVoicePass != nil)
        #expect(warmed == ["https://voice.invalid/healthz"])
    }

    @MainActor @Test func warmupIsLimitedPerHost() throws {
        let model = makeApp()
        var warmed: [String] = []
        model.warmVoiceServer = { warmed.append($0.absoluteString) }
        let first = try #require(URL(string: "wss://one.invalid/voice?key=fixture"))
        let second = try #require(URL(string: "wss://two.invalid/voice"))
        let start = ContinuousClock.now
        model.warmVoiceHost(first, at: start)
        model.warmVoiceHost(first, at: start.advanced(by: .seconds(299)))
        model.warmVoiceHost(second, at: start.advanced(by: .seconds(299)))
        model.warmVoiceHost(first, at: start.advanced(by: .seconds(300)))
        #expect(warmed == ["https://one.invalid/healthz", "https://two.invalid/healthz", "https://one.invalid/healthz"])
    }

    @Test func pauseAndTail() {
        var stream = VoiceSegmenter()
        let loud = Array(repeating: Int16(9000), count: voiceRate * 3)
        let short = stream.feed(loud)
        #expect(short.isEmpty)
        let end = loud.count + 7 * voiceRate / 10
        let cuts = stream.feed(Array(repeating: 0, count: end - loud.count + 13))
        #expect(cuts == [0..<end])
        let tail = stream.finish()
        #expect(tail == nil)
    }

    @Test func silenceAndSpeechWindowBoundary() {
        var stream = VoiceSegmenter()
        let silence = Array(repeating: Int16(0), count: 3 * voiceRate)
        let window = Array(repeating: Int16(9000), count: voiceRate / 10)
        let cuts = stream.feed(silence)
        #expect(cuts.isEmpty)
        _ = stream.feed(window + window)
        let shortTail = stream.finish()
        #expect(shortTail == nil)
        _ = stream.feed(silence)
        _ = stream.feed(window + window + window)
        let spokenTail = stream.finish()
        #expect(spokenTail == (silence.count..<(silence.count + 3 * window.count)))
    }

    @Test func shortAndForced() {
        var stream = VoiceSegmenter()
        let short = stream.feed(Array(repeating: 0, count: voiceRate))
        #expect(short.isEmpty)
        var rest = Array(repeating: Int16(9000), count: 24 * voiceRate)
        let dip = 23 * voiceRate + voiceRate / 2
        rest.replaceSubrange(dip..<(dip + voiceRate / 10), with: Array(repeating: 200, count: voiceRate / 10))
        let cuts = stream.feed(rest)
        let cut = voiceRate + dip + voiceRate / 10
        #expect(cuts == [0..<cut])
        let tail = stream.finish()
        #expect(tail == (cut..<(25 * voiceRate)))
    }

    private func noise(_ dbFS: Double, windows: Int, seed: inout UInt32) -> [Int16] {
        let target = 32_768 * pow(10.0, dbFS / 20)
        var samples: [Int16] = []
        for _ in 0..<windows {
            let window = (0..<(voiceRate / 10)).map { _ -> Double in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return 2 * Double(seed) / Double(UInt32.max) - 1
            }
            let energy = window.reduce(0.0) { $0 + $1 * $1 }
            let scale = target / sqrt(energy / Double(window.count))
            samples.append(contentsOf: window.map { Int16(clamping: Int(($0 * scale).rounded())) })
        }
        return samples
    }

    @Test func quietRoom() {
        speechAboveBackground(background: -62, voice: -44)
    }

    @Test func quietMicrophone() {
        // The old gate discarded this speech: −52 dBFS is below roughly −49 dBFS.
        speechAboveBackground(background: -75, voice: -52)
    }

    @Test func quietMicrophonePauses() {
        var seed: UInt32 = 42
        var watch = PauseWatch()
        let background = noise(-75, windows: 1, seed: &seed)
        let voice = noise(-52, windows: 1, seed: &seed)
        let windows = Array(repeating: background, count: 10) + Array(repeating: voice, count: 10)
            + Array(repeating: background, count: 10) + [voice]
        for (index, samples) in windows.enumerated() {
            let expected: [PauseWatch.Event]
            switch index + 1 {
            case 28: expected = [.quiet]
            case 31: expected = [.speaking]
            default: expected = []
            }
            let events = watch.feed(samples)
            #expect(events == expected)
        }
    }

    @Test func phoneWordsKeepQuietSegments() {
        var seed: UInt32 = 42
        let voice = noise(-68, windows: 35, seed: &seed)
        let background = noise(-75, windows: 7, seed: &seed)
        let window = voiceRate / 10
        let wordWindows: [[Int]] = [[], [5], [20, 30]]
        for marks in wordWindows {
            var stream = VoiceSegmenter()
            var cuts: [Range<Int>] = []
            // Establish the background before speech so the quiet cut follows the phrase.
            let samples = Array(background.prefix(window)) + voice + background
            for start in stride(from: 0, to: samples.count, by: window) {
                if marks.contains(start / window) { stream.noteWords(at: start) }
                cuts += stream.feed(Array(samples[start..<(start + window)]))
            }
            let tail = stream.finish()
            let stats = stream.endStats(sent: cuts.count)
            let kept = marks.contains(20)
            #expect(cuts == (kept ? [0..<samples.count] : []))
            #expect(tail == nil)
            #expect(stats["speech"] == 0)
            #expect(stats["kept_ph"].int() == (kept ? 1 : 0))
            #expect(stats["dropped"].int() == (kept ? 0 : 1))
        }
    }

    @Test func phoneWordsRespectForcedCut() {
        var seed: UInt32 = 42
        let background = noise(-75, windows: 1, seed: &seed)
        let voice = noise(-68, windows: 1, seed: &seed)
        let dip = noise(-85, windows: 1, seed: &seed)
        let window = voiceRate / 10
        for mark in [240, 248] {
            var stream = VoiceSegmenter()
            var cuts: [Range<Int>] = []
            for index in 0..<250 {
                if index == mark { stream.noteWords(at: index * window) }
                let samples = index.isMultiple(of: 2) ? background : voice
                cuts += stream.feed(index == 244 ? dip : samples)
            }
            let tail = stream.finish()
            let stats = stream.endStats(sent: cuts.count)
            let kept = mark == 240
            #expect(cuts == (kept ? [0..<(245 * window)] : []))
            #expect(tail == nil)
            #expect(stats["kept_ph"].int() == (kept ? 1 : 0))
            #expect(stats["dropped"].int() == (kept ? 1 : 2))
        }
    }

    @Test func phoneWordsKeepQuietTail() {
        var seed: UInt32 = 42
        let samples = noise(-68, windows: 20, seed: &seed)
        var stream = VoiceSegmenter()
        for kept in [true, false] {
            let cuts = stream.feed(samples)
            if kept { stream.noteWords(at: samples.count) }
            let tail = stream.finish()
            let stats = stream.endStats(sent: 0)
            #expect(cuts.isEmpty)
            #expect(tail == (kept ? 0..<samples.count : nil))
            #expect(stats["kept_ph"].int() == (kept ? 1 : 0))
            #expect(stats["dropped"].int() == (kept ? 0 : 1))
        }
    }

    @Test func noisyRoom() {
        speechAboveBackground(background: -46, voice: -34)
    }

    private func speechAboveBackground(background: Double, voice: Double) {
        var stream = VoiceSegmenter()
        var seed: UInt32 = 42
        var samples = noise(background, windows: 10, seed: &seed)
        samples += noise(voice, windows: 35, seed: &seed)
        samples += noise(background, windows: 10, seed: &seed)
        let cuts = stream.feed(samples)
        let tail = stream.finish()
        let stats = stream.endStats(sent: cuts.count)
        #expect(cuts == [0..<(52 * voiceRate / 10)])
        #expect(tail == nil)
        #expect(stats["windows"] == 55)
        #expect(stats["speech"] == 35)
        #expect(stats["sent"] == 1)
        #expect(stats["dropped"] == 1)
    }

    @Test func steadyBackgroundOnly() {
        var stream = VoiceSegmenter()
        var seed: UInt32 = 42
        let cuts = stream.feed(noise(-46, windows: 100, seed: &seed))
        let tail = stream.finish()
        #expect(cuts.isEmpty)
        #expect(tail == nil)
        let stats = stream.endStats(sent: cuts.count)
        #expect(stats["windows"] == 100)
        #expect(stats["speech"] == 0)
        #expect(stats["sent"] == 0)
        #expect(stats["dropped"] == 3)
    }

    @Test func immediateQuietVoice() {
        var stream = VoiceSegmenter()
        var seed: UInt32 = 42
        let cuts = stream.feed(noise(-44, windows: 10, seed: &seed))
        let tail = stream.finish()
        #expect(cuts.isEmpty)
        #expect(tail == (0..<voiceRate))
    }

    @Test func messagesAndPass() throws {
        #expect(CloudVoiceMessage(["type": "ready", "left_s": 17, "max_rec_s": 300]) == .ready(left: 17, maxRecording: 300))
        #expect(CloudVoiceMessage(["type": "segment", "seq": 2, "text": "abc"]) == .segment(2, "abc"))
        #expect(CloudVoiceMessage(["type": "final", "text": "abc"]) == .final("abc", seconds: 0, left: 0))
        #expect(CloudVoiceMessage(["type": "tidy", "text": "abc"]) == .tidy("abc", seconds: 0))
        #expect(CloudVoiceMessage(["type": "tidy_failed"]) == .tidyFailed(""))
        #expect(CloudVoiceMessage(["type": "error", "code": "quota"]) == .error("quota", message: ""))
        #expect(CloudVoiceMessage(["type": "future"]) == nil)
        let pass = try #require(VoicePass(["pass": "fixture", "exp": 1000, "url": "wss://fixture.invalid/voice"]))
        #expect(pass.fresh(now: 820))
        #expect(!pass.fresh(now: 821))
    }

    @Test func eligibilityAndFallback() {
        let legacy = Account(devices: [], state: [:])
        #expect(legacy.plan == "free" && legacy.proUntil == 0 && legacy.voice.cap == 0)
        #expect(legacy.voice.used == 0 && legacy.voice.resets.isEmpty)
        #expect(!AccountConfig([:]).voiceEnabled)
        #expect(AccountConfig(["voice": ["enabled": true]]).voiceEnabled)
        let pro = Account(devices: [], state: ["plan": "pro", "pro_until": 1000])
        let usage = VoiceUsage(["used_s": 60, "cap_s": 600, "resets": "2027-01-01"])
        #expect(usage.used == 60 && usage.cap == 600 && usage.resets == "2027-01-01")
        let ms = Account(devices: [], state: ["plan": "pro", "pro_until": 1_900_000_000_000])
        #expect(!ms.hasProVoice(enabled: true, now: 1_900_000_000))
        let status: JSONValue = ["local": ["ready": true]]
        for computer in [false, true] {
            let cloud = pro.hasProVoice(enabled: true, now: 999) && !computer
            #expect(voiceRoute(status: status, cloud: cloud) == (computer ? .computer : .cloud))
        }
        #expect(!pro.hasProVoice(enabled: true, now: 1000))
        #expect(!pro.hasProVoice(enabled: false, now: 999))
        #expect(voiceRoute(status: status, cloud: legacy.hasProVoice(enabled: true, now: 0)) == .computer)
    }
}
