import Foundation
import Testing
@testable import TeleplyModel
@testable import TeleplyState

/// Reuse the offline transport and deterministic clock. No device, photo library or account.
@MainActor
struct GiltChatTests {
    let fixture = DeskLinkTests()
    let key = "codex:a"
    let offer = #"{"value":"review","label":"自动审查","confirm":true,"option_key":"one-off-Z"}"#
    let change = #"{"value":"review","label":"自动审查","when":"next","was":"read"}"#

    private func waiting(_ hand: String, version: Int = 1, permission: String = "read") -> String {
        let card = #"{"id":"p","qid":"q","kind":"approval","answerable":true,"hand":\#(hand),"questions":[{"options":[{"key":"1","remembers":true},{"key":"one-off-Z"}]}]}"#
        return DeskComputer.rec("waiting", version, #","set":{"permission":{"value":"\#(permission)"}},"cards":[\#(card)]"#)
    }

    @Test func oldComputerAndExplicitVerification() async throws {
        let link = await fixture.linked(DeskComputer.rec())
        let old = try #require(link.record(key))
        #expect(!old.unverified && !old.stopUnconfirmed && old.verifiedAt == 0)
        let stale = DeskComputer.rec("running", 2, #","stop_unconfirmed":true,"unverified":true,"verified_at":1735555555555"#)
        await fixture.bring(link, "snapshot", DeskComputer.picture([stale]))
        let live = try #require(link.record(key))
        #expect(live.stopUnconfirmed && live.unverified && live.verifiedAt == 1_735_555_555_555)
        #expect(await link.stop(key, turn: live.turn).ok == false)
        link.recheck(key)
        #expect(await soon { !fixture.computer.bodies("look").isEmpty })
        #expect(fixture.computer.bodies("stop").isEmpty)
    }

    @Test func noInferredPermission() async throws {
        let incomplete = #"{"value":"review","label":"自动审查","confirm":false}"#
        let link = await fixture.linked(waiting(incomplete))
        #expect(link.record(key)?.cards.first?.hand == nil)
        let plain = DeskSay(option: "one-off-Z").into([:])
        #expect(plain["permission"] == nil && plain["confirmed"] == nil)
        let data = try JSONValue.parse(Data(offer.replacingOccurrences(of: "true", with: "false").utf8))
        let hand = try #require(DeskHand(data))
        let body = DeskSay(hand: hand, confirmed: false).into([:])
        #expect(body["confirmed"] == nil && body["option_key"] == "one-off-Z")
        #expect(await link.answer(key, "q", DeskSay(hand: hand, confirmed: true), pendingID: "p").ok == false)
        #expect(fixture.computer.bodies("answer").isEmpty)
    }

    @Test func oneRequestAndUndoToExactPreviousValue() async throws {
        let link = await fixture.linked(waiting(offer))
        let hand = try #require(link.record(key)?.cards.first?.hand)
        #expect(await link.answer(key, "q", DeskSay(hand: hand, confirmed: false), pendingID: "p").ok == false)
        let gate = Gate(), change = change
        fixture.computer.answers { route, _ in
            if route == "answer" {
                await gate.wait()
                return DeskComputer.yes(#","permission":\#(change)"#)
            }
            return DeskComputer.yes()
        }
        let say = DeskSay(hand: hand, confirmed: true)
        let request = Task { await link.answer(key, "q", say, pendingID: "p") }
        #expect(await soon { link.record(key)?.cards.first?.sending == say.mark })
        #expect(await link.answer(key, "q", DeskSay(option: "1"), pendingID: "p").ok == false)
        await gate.open()
        let result = await request.value
        #expect(result.ok && result.permission?.pick.moment == "next")
        let bodies = fixture.computer.bodies("answer")
        #expect(bodies.count == 1 && fixture.computer.bodies("set").isEmpty)
        let body = try #require(bodies.first)
        #expect(body["key"] == "codex:a" && body["qid"] == "q" && body["pending_id"] == "p")
        #expect(body["option_key"] == "one-off-Z" && body["confirmed"] == true && body["permission"] == "review")
        #expect(!body["request_id"].string().isEmpty && link.record(key)?.cards.isEmpty == true)
        let receipt = try #require(link.receipts[key])
        #expect(link.record(key)?.pick("permission")?.value == "review")
        #expect(await link.undo(receipt).ok)
        #expect(await link.undo(receipt).ok == false)
        #expect(fixture.computer.bodies("set") == [["key": "codex:a", "permission": "read"]])
    }

    @Test func busyStaysQuietAndRefusalKeepsTheCard() async throws {
        let link = await fixture.linked(waiting(offer))
        let hand = try #require(link.record(key)?.cards.first?.hand)
        let say = DeskSay(hand: hand, confirmed: true)
        fixture.computer.answers { _, _ in DeskComputer.no(409, "正在处理", "busy") }
        let busy = await link.answer(key, "q", say, pendingID: "p")
        #expect(!busy.ok && busy.text.isEmpty)
        fixture.computer.answers { _, _ in DeskComputer.no(409, "请先关闭电脑上的窗口", "held") }
        let refusal = await link.answer(key, "q", say, pendingID: "p")
        #expect(!refusal.ok && refusal.text == "请先关闭电脑上的窗口")
        #expect(link.record(key)?.cards.first?.sending == "")
        #expect(link.record(key)?.pick("permission")?.value == "read")
        #expect(link.receipts[key] == nil && fixture.computer.bodies("set").isEmpty)
    }

    @Test func offlineNeedsFreshSnapshotAndManualRetryKeepsRequestID() async throws {
        let record = waiting(offer)
        let link = await fixture.linked(record)
        let hand = try #require(link.record(key)?.cards.first?.hand)
        let say = DeskSay(hand: hand, confirmed: true)
        fixture.computer.answers { _, _ in throw DeskComputer.Cut() }
        #expect(await link.answer(key, "q", say, pendingID: "p").reason == "offline")
        #expect(await link.answer(key, "q", say, pendingID: "p").ok == false)
        #expect(await soon { fixture.computer.connections == 2 })
        await fixture.bring(link, "snapshot", DeskComputer.picture([record], seq: 2))
        #expect(fixture.computer.bodies("answer").count == 1)
        fixture.computer.answers { _, _ in DeskComputer.no(409, "gone", "pending_gone") }
        #expect(await link.answer(key, "q", say, pendingID: "p").text.isEmpty)
        let requests = fixture.computer.bodies("answer")
        #expect(requests.count == 2 && requests.first == requests.last)
        #expect(link.record(key)?.cards.isEmpty == true)
    }

    @Test func offlineAlreadyChangedNeverReplays() async throws {
        let link = await fixture.linked(waiting(offer))
        let hand = try #require(link.record(key)?.cards.first?.hand)
        let say = DeskSay(hand: hand, confirmed: true)
        fixture.computer.answers { _, _ in throw DeskComputer.Cut() }
        _ = await link.answer(key, "q", say, pendingID: "p")
        #expect(await soon { fixture.computer.connections == 2 })
        await fixture.bring(link, "snapshot", DeskComputer.picture([waiting(offer, version: 2, permission: "review")]))
        #expect(link.record(key)?.cards.first?.hand == nil)
        #expect(await link.answer(key, "q", say, pendingID: "p").ok == false)
        #expect(fixture.computer.bodies("answer").count == 1)
    }

    @Test func changedCardKeepsPermissionReceiptAndNewWording() async throws {
        let link = await fixture.linked(waiting(offer))
        let hand = try #require(link.record(key)?.cards.first?.hand)
        let change = change
        fixture.computer.answers { _, _ in
            .json(#"{"reason_code":"pending_changed","error":"重新看一下","permission":\#(change),"card":{"qid":"q","id":"p2","kind":"approval"}}"#, status: 409)
        }
        let result = await link.answer(key, "q", DeskSay(hand: hand, confirmed: true), pendingID: "p")
        #expect(!result.ok && result.text == "重新看一下")
        #expect(link.record(key)?.cards.first?.id == "p2" && link.receipts[key]?.permission.was == "read")
        await fixture.time.advance(5_100)
        #expect(link.receipts[key] == nil)
    }
}
