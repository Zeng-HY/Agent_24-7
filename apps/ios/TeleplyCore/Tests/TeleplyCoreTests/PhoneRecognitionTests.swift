import Foundation
import TeleplyModel
import Testing

struct PhoneRecognitionTests {
    @Test func longReplacementAfterResuming() {
        var words = HeardStretches()
        #expect(words.count == 0)
        words.take("今天天气很好")
        var withoutPause = words
        // Without a pause signal, the original revision rule still applies.
        withoutPause.take("我们去公园吧")
        #expect(withoutPause.text == "我们去公园吧")
        words.quiet()
        words.speaking()
        words.take("我们去公园吧")
        #expect(words.text == "今天天气很好我们去公园吧")
        #expect(words.count == 2)
    }

    @Test func cumulativeRecognitionAfterResuming() {
        var words = HeardStretches()
        words.take("今天天气很好")
        words.quiet()
        words.take("今天天气很好。")
        words.speaking()
        words.take("今天天气很好。我们")
        words.take("今天天气很好。我们去公园")
        #expect(words.text == "今天天气很好。我们去公园")
        #expect(words.earlier.isEmpty && words.count == 1)
        words.take("我们看一下这个问题")
        #expect(words.count == 1)
    }

    @Test func revisionDuringSilence() {
        var words = HeardStretches()
        words.take("是的")
        words.quiet()
        words.take("实际上")
        #expect(words.text == "实际上")
    }

    @Test func newTaskCannotReclaimOldWords() {
        var words = HeardStretches()
        words.take("我们走吧")
        words.taskEnded()
        words.take("")
        words.take("我们")
        words.take("我们走吧好")
        #expect(words.text == "我们走吧我们走吧好")
        #expect(words.count == 2)
    }

    @Test func shortPrefixCannotReclaimLongerStretch() {
        var words = HeardStretches()
        words.take("然后")
        words.take("然后", closes: true)
        words.take("我们看一下这个问题")
        words.take("然后再说")
        #expect(words.text == "然后我们看一下这个问题然后再说")
        #expect(words.count == 3)
    }

    private func tone(_ amplitude: Double, windows: Int) -> [Int16] {
        (0..<(windows * voiceRate / 10)).map { index in
            Int16(amplitude * sin(2 * Double.pi * 200 * Double(index) / Double(voiceRate)))
        }
    }

    private func detect(_ samples: [Int16], chunk: Int = 1365) -> (events: [PauseWatch.Event], ends: [Int]) {
        var watch = PauseWatch()
        var events: [PauseWatch.Event] = []
        var ends: [Int] = []
        for start in stride(from: 0, to: samples.count, by: chunk) {
            let end = min(start + chunk, samples.count)
            for event in watch.feed(Array(samples[start..<end])) {
                events.append(event)
                ends.append(end)
            }
        }
        return (events, ends)
    }

    @Test func pausesAreIndependentOfTapSizeAndVolume() {
        for (voice, background) in [(3000.0, 30.0), (400.0, 40.0)] {
            let samples = tone(voice, windows: 10) + tone(background, windows: 10) + tone(voice, windows: 5)
            let taps = detect(samples)
            let windows = detect(samples, chunk: voiceRate / 10)
            #expect(taps.events == [.quiet, .speaking])
            #expect(windows.events == taps.events)
            #expect(windows.ends == [18 * voiceRate / 10, 21 * voiceRate / 10])
            for (observed, expected) in zip(taps.ends, windows.ends) {
                #expect(observed >= expected && observed - expected < voiceRate / 10)
            }
        }
    }

    @Test func silenceAndBriefGapsDoNotSplitSpeech() {
        #expect(detect(tone(30, windows: 20)).events.isEmpty)
        #expect(detect(tone(3000, windows: 2) + tone(30, windows: 10)).events.isEmpty)
        let briefGap = tone(3000, windows: 10) + tone(30, windows: 5) + tone(3000, windows: 10)
        #expect(detect(briefGap).events.isEmpty)
    }

    @Test func recognitionRestartLimits() {
        #expect(recognitionRestartDelay(heardWords: true, emptyInARow: 0, tasks: 29) == .zero)
        for count in 1...2 {
            #expect(recognitionRestartDelay(heardWords: false, emptyInARow: count, tasks: count) == .seconds(1))
        }
        #expect(recognitionRestartDelay(heardWords: false, emptyInARow: 3, tasks: 3) == nil)
        for heard in [false, true] {
            #expect(recognitionRestartDelay(heardWords: heard, emptyInARow: 1, tasks: 30) == nil)
        }
    }

    @Test func numericEndStatsFitServerLog() throws {
        var phone = PhoneRecognitionStats()
        phone.tasks = 3
        phone.ends = 2
        phone.lastError = 1101
        phone.onDevice = true
        phone.parts = 4
        phone.characters = 85
        phone.pauses = 3
        phone.channels = 2
        phone.defaultMode = true
        phone.english = true
        var segmenter = VoiceSegmenter()
        _ = segmenter.feed(tone(3000, windows: 32))
        _ = segmenter.finish()
        let stats = phone.endStats(segmenter: segmenter, sent: 1, connectMS: 234, passMS: 321, tries: 1, gainDB: 24, reconnects: 2)
        var expected: [String: JSONValue] = [
            "windows": 32, "speech": 32, "sent": 1, "dropped": 0,
            "kept_snd": 0, "kept_ph": 0, "floor_db": -44, "peak_db": -24
        ]
        let extra: [String: JSONValue] = [
            "connect_ms": 234, "pass_ms": 321, "tries": 1, "gain_db": .number(24),
            "ph_tasks": 3, "ph_ends": 2, "ph_err": 1101, "ph_dev": 1,
            "ph_parts": 4, "ph_chars": 85, "ph_quiet": 3, "in_ch": 2, "rc": 2, "mic_def": 1, "ph_en": 1
        ]
        for (key, value) in extra { expected[key] = value }
        #expect(stats.object == expected)
        var fields: [String] = []
        for key in stats.object.keys.sorted() {
            #expect(key.count <= 20)
            guard case .number = stats[key] else {
                Issue.record("Expected a numeric field")
                return
            }
            let value = String(decoding: try stats[key].encoded(), as: UTF8.self)
            fields.append("\"\(key)\": \(value)")
        }
        let log = "{" + fields.joined(separator: ", ") + "}"
        #expect(log.utf8.count <= 350)
    }
}
