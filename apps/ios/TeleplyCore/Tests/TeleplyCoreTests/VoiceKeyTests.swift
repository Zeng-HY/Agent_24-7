import Foundation
import Testing
import TeleplyIsland
@testable import TeleplyModel

struct VoiceKeyTests {
    private let t = ContinuousClock.now
    private func tone(_ seconds: Double, loud: Double = 4_000) -> [Int16] {
        (0..<Int(seconds * Double(voiceRate))).map { Int16(loud * sin(Double($0) * 0.13)) }
    }
    /// A quiet room.
    private func room(_ seconds: Double) -> [Int16] { (0..<Int(seconds * Double(voiceRate))).map { $0 % 3 == 0 ? 1 : 0 } }

    @Test func onePressToSpeakTheNextToSend() {
        let long = Duration.seconds(2)
        #expect(VoiceKey.press(on: nil, since: .zero) == .begin)
        #expect(VoiceKey.press(on: .preparing, since: long) == .finish)
        #expect(VoiceKey.press(on: .recording, since: long) == .finish)
        #expect(VoiceKey.press(on: .reading, since: long) == .ignore)
        #expect(VoiceKey.press(on: .counting, since: long) == .sendNow)
        // The one before is on its way by itself.
        for phase in [VoicePhase.sending, .sent, .kept, .failed] { #expect(VoiceKey.press(on: phase, since: long) == .begin) }
        // One press can arrive twice, whatever it did.
        for phase in [VoicePhase.preparing, .recording, .reading, .counting, .sending, .sent, .kept, .failed] {
            #expect(VoiceKey.press(on: phase, since: .milliseconds(400)) == .ignore)
        }
    }

    @Test func onlyAPressSends() {
        let ends: [VoiceKey.End] = [.pressed, .dropped, .noSound, .nothing, .deaf, .silence, .limit, .stalled, .interrupted]
        #expect(ends.filter(\.sends) == [.pressed])
        #expect(ends.filter(\.keeps) == [.silence, .limit, .stalled, .interrupted])
    }

    @Test func aMicrophoneThatGivesNothing() {
        var watch = VoiceKey.Watch(began: t)
        #expect(watch.end(at: t + .seconds(2)) == nil && !watch.heard)
        #expect(watch.end(at: t + .seconds(3)) == .noSound)
        watch.feed([], at: t + .seconds(2))
        watch.feed([0, 0, 0, 0], at: t + .seconds(2))
        #expect(!watch.heard)
        watch.feed(room(0.2), at: t + .seconds(2))
        #expect(watch.heard && !watch.spoke && watch.end(at: t + .seconds(3)) == nil)
        #expect(watch.end(at: t + .seconds(5)) == .stalled)
    }

    @Test func nobodySpeaksAndSomebodyStops() {
        var quiet = VoiceKey.Watch(began: t)
        for second in 0..<20 { quiet.feed(room(1), at: t + .seconds(second)) }
        #expect(quiet.end(at: t + .seconds(19)) == nil)
        #expect(quiet.end(at: t + .seconds(20)) == .nothing)
        // A click is no word; a soft voice the recogniser understands is one.
        var soft = VoiceKey.Watch(began: t)
        soft.feed(tone(0.1), at: t)
        #expect(!soft.spoke)
        soft.words(at: t + .seconds(1))
        #expect(soft.spoke)

        var spoken = VoiceKey.Watch(began: t)
        spoken.feed(tone(2), at: t + .seconds(2))
        #expect(spoken.spoke)
        for second in 3...62 { spoken.feed(room(1), at: t + .seconds(second)) }
        #expect(spoken.end(at: t + .seconds(61)) == nil)
        #expect(spoken.end(at: t + .seconds(62)) == .silence)
        // Words and the pauses between them; a tone that never changes would be a fan.
        for second in 63...300 { spoken.feed(tone(0.4) + room(0.6), at: t + .seconds(second)) }
        #expect(spoken.end(at: t + .seconds(299)) == nil)
        #expect(spoken.end(at: t + .seconds(300)) == .limit)
    }

    @Test func theCardLeadsBackToItsQuestion() throws {
        let session = UUID().uuidString
        let link = try #require(VoiceLink.url(session))
        #expect(link.absoluteString == "teleply://ask?s=" + session && VoiceLink.session(link) == session)
        for other in ["teleply://ask", "teleply://ask?s=1", "teleply://open?s=" + session, "https://ask?s=" + session] {
            #expect(VoiceLink.session(try #require(URL(string: other))) == nil)
        }
    }

    @Test func twoRefusalsAreEnoughForOneSystem() {
        var behind = VoiceKey.Behind(system: "26.5|70")
        #expect(behind.worthTrying)
        behind.refused(on: "26.5|70", at: 1_000)
        #expect(behind.worthTrying)
        behind.refused(on: "26.5|70", at: 2_000)
        #expect(!behind.worthTrying)
        #expect(!behind.known(on: "26.5|70", at: 3_000).worthTrying && behind.known(on: "27.0|70", at: 3_000).worthTrying)
        // A day later it may only have been a bad moment. A clock that was set back tells nothing.
        #expect(!behind.known(on: "26.5|70", at: 88_000).worthTrying && behind.known(on: "26.5|70", at: 88_500).worthTrying)
        #expect(behind.known(on: "26.5|70", at: 100).worthTrying)
        behind.refused(on: "27.0|70", at: 3_000)
        #expect(behind.refusals == 1 && behind.system == "27.0|70")
    }
}
