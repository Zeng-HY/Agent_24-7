import Foundation
import Testing
@testable import TeleplyModel

struct VoiceEditTests {
    private func changes(_ original: String, _ edited: String) -> [JSONValue] {
        let placement = placeDictation("开头｜结尾", original, start: 3)
        let sent = placement.draft.replacingOccurrences(of: original, with: edited)
        let spans = VoiceDraftSpan.updating([VoiceDraftSpan(placement)], from: placement.draft, to: sent)
        return VoiceDraftSpan.corrections(spans, sent: sent).map(\.body)
    }

    @Test func learnsOneOrTwoShortReplacements() {
        #expect(changes("教员", "焦元") == [["heard": "教员", "typed": "焦元"]])
        #expect(changes("明天请教员来开会", "明天请焦元来开会") == [["heard": "教员", "typed": "焦元"]])
        #expect(changes("明天跟义卖的教员开会", "明天跟易迈的焦元开会") ==
                [["heard": "义卖", "typed": "易迈"], ["heard": "教员", "typed": "焦元"]])
    }

    @Test func ignoresRewritePunctuationSpacesAndDeletedDictation() {
        #expect(changes("下周要请教员来开会", "今天先整理桌面。").isEmpty)
        #expect(changes("明天跟易迈开会", "明天，跟 易迈开会！").isEmpty)
        #expect(changes("下周开会", "").isEmpty)
        #expect(changes("下周开会", "下周开会").isEmpty)
        let isolated = placeDictation("", "教员", start: 0)
        let single = VoiceDraftSpan.updating([VoiceDraftSpan(isolated)], from: isolated.draft, to: "焦元")
        #expect(VoiceDraftSpan.corrections(single, sent: "焦元").isEmpty)
        let long = String(repeating: "甲", count: 13)
        #expect(changes("今天听到" + long + "需要确认这个长名字", "今天听到乙需要确认这个长名字").isEmpty)
    }

    @Test func followsEditsOutsideTheSpanAndAbandonsAmbiguousBoundaries() {
        let placed = placeDictation("前文后文", "请教员明天来", start: 2)
        var draft = placed.draft
        var spans = [VoiceDraftSpan(placed)]
        for next in ["补充" + draft, "补充前文请焦元明天来后文", "补充前文请焦元明天来新结尾"] {
            spans = VoiceDraftSpan.updating(spans, from: draft, to: next)
            draft = next
        }
        #expect(VoiceDraftSpan.corrections(spans, sent: draft).map(\.body) == [["heard": "教员", "typed": "焦元"]])
        let pasted = "补充另写的段落明天来新结尾"
        let crossed = VoiceDraftSpan.updating(spans, from: draft, to: pasted)
        #expect(VoiceDraftSpan.corrections(crossed, sent: pasted).isEmpty)
    }

    @Test func capsOneSendAcrossMultipleRecordingsAndNeverIncludesTheDraft() {
        let first = placeDictation("", "明天请教员参加会议", start: 0)
        let second = placeDictation(first.draft, "再请义卖联系园桥还有柳南", start: first.draft.count)
        var spans = [VoiceDraftSpan(first), VoiceDraftSpan(second)]
        var draft = second.draft
        for (heard, typed) in [("教员", "焦元"), ("义卖", "易迈"), ("园桥", "宇岩桥"), ("柳南", "柳楠")] {
            let next = draft.replacingOccurrences(of: heard, with: typed)
            spans = VoiceDraftSpan.updating(spans, from: draft, to: next)
            draft = next
        }
        let pairs = VoiceDraftSpan.corrections(spans, sent: draft)
        #expect(pairs.count == 3)
        #expect(pairs.first?.body == ["heard": "教员", "typed": "焦元"])
        #expect(pairs.allSatisfy { Set($0.body.object.keys) == ["heard", "typed"] && $0.heard.count <= 12 && $0.typed.count <= 12 })
    }
}
