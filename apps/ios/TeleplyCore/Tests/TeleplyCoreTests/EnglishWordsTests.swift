import Foundation
import Testing
import TeleplyIsland
@testable import TeleplyModel

/// The second batch's English: the sentences the package builds itself (usage dates and time left, the island's
/// times, why a file cannot be opened, the steer line and the check line). Each function takes `language:`, so the
/// tests never touch the app-wide labels and can run side by side.
struct EnglishWordsTests {
    private let zone = TimeZone(identifier: "Asia/Shanghai")!

    /// 10:22 on 11-17 (Beijing), the hand-off's example moment.
    private func moment(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Int64 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second)
        return Int64(((calendar.date(from: parts)?.timeIntervalSince1970 ?? 0) * 1000).rounded())
    }

    private func seconds(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
        moment(month, day, hour, minute) / 1000
    }

    private var now: Int64 { moment(11, 17, 10, 22) }

    private func weekly(_ resetsAt: Int64?, used: Int = 84, name: String = "Weekly") -> UsageWindow {
        UsageWindow(kind: "weekly", name: name, usedPercent: used, resetsAt: resetsAt)
    }

    // MARK: 用量

    @Test func theResetDayAndTimeInEnglish() {
        #expect(resetLine(weekly(seconds(11, 17, 20, 54)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Resets today 20:54 (in 10 hr 32 min)")
        #expect(resetLine(weekly(seconds(11, 18, 20, 54)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Resets tomorrow 20:54 (in 1 d 10 hr)")
        #expect(resetLine(weekly(seconds(11, 21, 15, 0)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Resets Nov 21 15:00 (in 4 d 4 hr)")
        #expect(resetLine(weekly(seconds(11, 17, 9, 0)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Reset time has passed")
        #expect(resetLine(weekly(seconds(11, 17, 9, 0)), source: "records", nowMs: now, zone: zone, language: "en")
                == "Reset time has passed; it updates at Codex’s next reply on the computer.")
    }

    @Test func theTimeLeftInEnglishIsTheLongestUnitThatFits() {
        #expect(resetLine(weekly(seconds(11, 17, 13, 34)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Resets today 13:34 (in 3 hr 12 min)")
        #expect(resetLine(weekly(seconds(11, 17, 10, 47)), source: "live", nowMs: now, zone: zone, language: "en")
                == "Resets today 10:47 (in 25 min)")
        #expect(resetLine(weekly(seconds(11, 17, 10, 23)), source: "live", nowMs: moment(11, 17, 10, 22, 30), zone: zone,
                          language: "en")
                == "Resets today 10:23 (soon)")
    }

    @Test func theExpiryAndTheSourceInEnglish() {
        let credit = ResetCredit(id: "c", title: "Full reset", expiresAt: seconds(12, 13, 6, 48))
        #expect(resetExpiryLine(credit, zone: zone, language: "en") == "Expires Dec 13")
        #expect(sourceLine(source: "live", asOf: now - 30_000, nowMs: now, zone: zone, language: "en")
                == "Read from Codex just now")
        #expect(sourceLine(source: "live", asOf: now - 5 * 60_000, nowMs: now, zone: zone, language: "en")
                == "Read from Codex 5 min ago")
        #expect(sourceLine(source: "records", asOf: now, nowMs: now, zone: zone, language: "en")
                == "From Codex’s last reply on the computer (10:22). Anything used elsewhere since then isn’t counted here.")
    }

    @Test func aNewAssistantsUsageInEnglish() {
        var withText = weekly(nil)
        withText.resetsText = "12:20"
        #expect(agentWindowLine(withText, source: "live", nowMs: now, zone: zone, language: "en") == "12:20 reset")
        #expect(agentUsageLine(AgentUsage(id: "gemini"), name: "Gemini", language: "en")
                == "Couldn’t read Gemini’s usage.")
    }

    @Test func theConfirmationInEnglish() {
        let credit = ResetCredit(id: "c", title: "Full reset", expiresAt: seconds(12, 13, 6, 48))
        let expected = "Codex’s usage limits come back right away. Once used, a reset can’t be taken back.\n"
            + "Using: Full reset, Expires Dec 13\n"
            + "Weekly still has 16% left; using a reset now may waste it."
        #expect(confirmText(credit, windows: [weekly(nil)], zone: zone, language: "en") == expected)
        #expect(confirmText(nil, windows: [], zone: zone, language: "en")
                == "Codex’s usage limits come back right away. Once used, a reset can’t be taken back.")
    }

    // MARK: 灵动岛

    @Test func theIslandTimesInEnglish() {
        #expect(IslandWords.duration(12, language: "en") == "12 sec")
        #expect(IslandWords.duration(180, language: "en") == "3 min")
        #expect(IslandWords.duration(185, language: "en") == "3 min 5 sec")
        #expect(IslandWords.duration(7200, language: "en") == "2 hr")
        #expect(IslandWords.duration(7500, language: "en") == "2 hr 5 min")
        #expect(IslandWords.duration(-1, language: "en") == "0 sec")
    }

    // MARK: 文件打不开的原因

    @Test func whyAFileCannotBeOpenedInEnglish() {
        #expect(fileNoteShort("missing", language: "en") == "File deleted")
        #expect(fileNoteShort("unsupported", language: "en") == "Can’t show this file")
        #expect(fileNoteFull("not_found", "", language: "en")
                == "This file wasn’t found on the computer (the answer gave a relative path, and it isn’t in the conversation folder)")
        #expect(fileNoteFull("too_large", "The computer says it is too big.", language: "en")
                == "The computer says it is too big.")
        #expect(unshownReason(kind: "image", size: 31 * 1024 * 1024, limit: 10 * 1024 * 1024, looks: true, language: "en")
                == "This image is over 30 MB, so it isn’t shown here")
        #expect(unshownReason(kind: "image", size: 1, limit: 10, looks: false, language: "en")
                == "The phone can’t show this kind of file")
        #expect(truncationNotice(shownBytes: 1_048_576, totalBytes: 2_097_152, language: "en")
                == "Only the first 1.0 MB of 2.0 MB is shown; save the file to see all of it")
        var cut = Message(id: "m", role: "assistant", text: "abc")
        cut.length = 3
        #expect(expandLabel(cut, language: "en") == "Show Full Text (3 characters)")
    }

    // MARK: 插话和核对

    @Test func theSteerAndCheckLinesInEnglish() {
        #expect(steerWaitingText(name: "Codex", seconds: 3, language: "en")
                == "Waiting for Codex to finish this step · 3 s")
        #expect(killCommandConfirmText(name: "Codex", language: "en")
                == "The command that Codex is running will be ended and its result discarded; your words go to Codex right away.")
        #expect(checkResultText(state: "unknown", missing: true, label: "电脑没收到", language: "en")
                == "Checked: Computer didn’t receive it")
        #expect(claudeCheckResultText(delivered: false, queued: false, language: "en")
                == "Checked: Not in Claude’s record yet")
        #expect(timingWords(PhoneTiming(request: "r", roundtripMs: 800, serverMs: 300), language: "en")
                == "Phone → computer 0.5 s · Computer 0.3 s")
    }
}
