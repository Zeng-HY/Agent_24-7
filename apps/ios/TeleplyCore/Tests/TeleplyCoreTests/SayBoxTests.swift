import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

@MainActor
struct SayBoxTests {
    let time = HandPacer()
    let target = SayTarget.chat(DeskItem(key: "codex:a"), quote: "")

    private func box() -> SayBox {
        let clock = time
        return SayBox(pacer: clock, now: { clock.now }, newID: { newSideChatRequestID() })
    }

    @Test func countdownAndAcknowledgement() async {
        let box = box()
        var given: [SayBox.Words] = []
        box.deliver = { given.append($0); return nil }
        box.propose(target, "  hello\n", open: false)
        await time.advance(2_999)
        #expect(given.isEmpty)
        let other = target.given(to: "claude")
        box.aim(other)
        await time.advance(1)
        #expect(given.map(\.text) == ["hello"])
        #expect(box.words == nil && box.sent?.target == other)
        await time.advance(1_999)
        #expect(box.sent?.target == other)
        await time.advance(1)
        #expect(box.sent == nil)
    }

    @Test func theWordsWaitForAFingerOnTheGlass() async {
        let box = box()
        var given: [String] = []
        var finger = true
        box.deliver = { given.append($0.text); return nil }
        box.touched = { finger }
        box.propose(target, "first", open: false)
        await time.advance(3_000)
        await time.advance(400)
        #expect(given.isEmpty && box.words?.stage == .counting)
        #expect(box.take()?.text == "first")
        box.propose(target, "second", open: false)
        await time.advance(3_000)
        await time.advance(100)
        finger = false
        await time.advance(100)
        #expect(given == ["second"])
        // A thumb that only lies there keeps them three seconds, not longer.
        finger = true
        box.propose(target, "third", open: false)
        await time.advance(3_000)
        for _ in 0..<29 { await time.advance(100) }
        #expect(given == ["second"])
        await time.advance(100)
        #expect(given == ["second", "third"])
    }

    @Test func transcriptionAndPatience() async {
        let box = box()
        var given: [String] = []
        box.deliver = { given.append($0.text); return nil }
        box.propose(target, "first", open: true)
        await time.advance(5_000)
        #expect(given.isEmpty && box.words?.until == 0)
        box.improve("better")
        box.improve(" ")
        box.settle()
        box.improve("late")
        await time.advance(999)
        #expect(given.isEmpty)
        await time.advance(1)
        #expect(given == ["better"])
        box.propose(target, "second", open: true)
        await time.advance(12_000)
        #expect(box.words?.open == false && box.words?.until == time.now + 1_000)
        await time.advance(1_000)
        #expect(given == ["better", "second"])
    }

    @Test func replacementAndTake() async {
        let box = box()
        var given: [String] = []
        box.deliver = { given.append($0.text); return nil }
        box.propose(target, "first", open: true)
        box.propose(target, "second", open: false)
        box.propose(target, "  ", open: false)
        #expect(await soon { given == ["first"] })
        #expect(box.take()?.text == "second")
        await time.advance(13_000)
        #expect(given == ["first"] && box.words == nil)
    }

    @Test func failureAndRetry() async throws {
        let box = box()
        var ids: [String] = []
        box.deliver = { ids.append($0.id); return ids.count == 1 ? "offline" : nil }
        box.propose(target, "try", open: false, wait: false)
        #expect(await soon { box.words?.stage == .failed("offline") })
        let id = try #require(box.words?.id)
        box.retry()
        #expect(await soon { box.sent?.id == id })
        #expect(ids == [id, id])
        var forgotten = ""
        box.forget = { forgotten = $0.id }
        box.deliver = { _ in "offline" }
        box.propose(target, "edit", open: false, wait: false)
        #expect(await soon { box.words?.stage == .failed("offline") })
        let taken = try #require(box.take())
        #expect(forgotten == taken.id && box.words == nil)
    }

    @Test func aDifferentComputerNeverReceivesTheWords() async {
        let box = box()
        var device = "old"
        box.here = { ("scope", device) }
        var delivered = false
        box.deliver = { _ in delivered = true; return nil }
        box.propose(target, "stay", open: false)
        device = "new"
        await time.advance(3_000)
        let changed = Labels.pick("电脑换了，没有发出去", english: "The computer changed; not sent")
        #expect(!delivered && box.words?.stage == .failed(changed))
        box.clear()
        #expect(box.places.isEmpty)
    }

    @Test func displacedFailureAndSwitch() async {
        let box = box()
        let clock = time
        var device = "old"
        box.here = { ("scope", device) }
        var kept: [String] = []
        box.keep = { [weak box] words in kept.append((box?.places[words.id]?.device ?? "") + "/" + words.text) }
        box.deliver = { _ in
            try? await clock.wait(.seconds(1))
            return "lost"
        }
        box.propose(target, "one", open: false, wait: false)
        #expect(box.take() == nil)
        box.propose(target, "two", open: false)
        await clock.advance(1_000)
        #expect(kept == ["old/one"] && box.words?.text == "two")
        device = "new"
        box.clear()
        await clock.advance(4_000)
        #expect(kept == ["old/one", "old/two"] && box.places.isEmpty && box.sent == nil)
    }
}
