import Foundation

/// 0.6.6: the note a send's saved body gets when the source ran it as a command of its own (Codex's and DeepSeek's
/// /compact, or Codex's /goal status|pause|resume|clear): no message of it ever comes into the record, so it does not
/// wait in the timeline. Real turns (`intent == "start"`) are never treated as bubbleless commands.
public let commandNote = "_command"
/// dev.102: reply intent saved beside a command note when known; `"start"` always keeps its outbox bubble.
public let commandIntentNote = "_command_intent"

/// 11-01: the notes a send keeps in its body for finding its message in the record, written by ChatModel.dispatch and
/// never sent. `claudeOffsetNote` is where Claude's record stood when the computer pressed Enter; `acceptedAtNote` is
/// when the computer took the send on its own clock (milliseconds). Claude's and DeepSeek's record times come from the
/// computer, and its clock was 13 s behind the phone's: comparing them with the phone's clock kept the send waiting.
public let claudeOffsetNote = "_claude_offset"
public let acceptedAtNote = "_accepted_at"
/// 11-16: the words the computer actually wrote into Claude's record (a quote added, "请查看这些图片。" for pictures
/// alone, a 6000-character cut). Matching on the phone's own words never found those.
public let claudeCheckTextNote = "_claude_check_text"
/// Why the computer turned a send away, in its own words.
public let sendErrorNote = "_send_error"

/// A label as this phone wrote it: in Chinese, or as an English phone has it (receiptLabel).
public func labelled(_ record: Submission, _ words: String...) -> Bool {
    words.contains { record.label == $0 || record.label == Hints.inEnglish($0) }
}

/// Sends that are on this phone but not in the conversation's record yet (0.6.5). A send stays in the timeline, in the
/// light "not yet in the record" style, until the record has the same message; then the record's row replaces it.
///
/// Codex keeps the phone's request id on the message, so that is exact. Claude and DeepSeek keep none, and words that waited
/// are sent again under a number of the computer's own: such messages are matched by words, and then by where the record
/// stood (Claude, its position) or by the computer's own time of accepting the send (both). Without either (an older
/// computer) the words and 120 s are all there is. If ten minutes have passed and the record already has a later user
/// message, the send is given up and left to 核对发送记录.
///
/// 11-02: the page holds the newest 60 rows, so a send's row leaves it once a long turn has written that many more.
/// [olderUnread] says older rows are not read: when the page begins after a send, its row is back there, not missing.
/// Three sends of the day before sat under a turn's newest rows, through several compactions, with no later user
/// message in the page to give them up. One still queued is not in the record at all, and stays.
///
/// 12-23: what never reached the computer (未接收, 电脑没收到) has no bubble; it stands above the input by its first words.
public func outboxSends(_ submissions: [Submission], messages: [Message], now: Int64, olderUnread: Bool = false) -> [Submission] {
    let users = messages.filter { $0.role == "user" }
    let mine = Set(submissions.map(\.request))
    var used = Set<String>()
    var kept: [Submission] = []
    for record in submissions.sorted(by: { $0.created < $1.created }) {
        guard record.action == "send", !record.request.isEmpty else { continue }
        guard !labelled(record, "未接收", missingLabel, "已取消排队", "已移除") else { continue }
        if record.body.contains(commandNote), let notes = try? JSONValue.parse(Data(record.body.utf8)),
           !notes[commandNote].string().isEmpty, notes[commandIntentNote].string() != "start" { continue }
        // 11-16: 已送达 is the computer's word that the record has it. A minute later the record is the truth, so
        // the light bubble goes even when this page cannot see that row (the page may be only the newest 60 rows).
        if labelled(record, "已送达"), now - sendBase(record) >= 60_000 { continue }
        if let found = users.first(where: { !used.contains($0.id) && $0.request == record.request }) {
            used.insert(found.id)
            continue
        }
        if let found = users.first(where: { !used.contains($0.id) && !mine.contains($0.request) && matches($0, record) }) {
            used.insert(found.id)
            continue
        }
        if olderUnread, !labelled(record, "已排队"), pageBegins(messages, after: record) { continue }
        let sentAt = Double(sendBase(record)) / 1000
        let later = users.contains { message in
            guard let written = writtenAt(message) else { return false }
            return written > sentAt + 1
        }
        if now - sendBase(record) >= 10 * 60_000 && later { continue }
        kept.append(record)
    }
    return kept
}

/// Words the computer keeps for later stand above the input already: not a second time as a bubble. [old]: an older computer's
/// queue, which has only the words.
public func besideQueue(_ sends: [Submission], _ rec: DeskRecord?, old: [Queued] = []) -> [Submission] {
    if let rec {
        let kept = Set(rec.queue.map(\.rid))
        return sends.filter { !kept.contains($0.request) }
    }
    let kept = Set(old.map { squeezed($0.text) })
    return sends.filter { !labelled($0, "已排队") || !kept.contains(squeezed($0.text)) }
}

/// What did not reach the computer and was not said again since; the newest first. One from more than an hour ago is named only
/// while nothing was said after it: who went on with something else has done without it.
public func unsent(_ sends: [Submission], now: Int64) -> [Submission] {
    func words(_ record: Submission) -> String { record.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    return sends.filter { lost in
        guard lost.action == "send", labelled(lost, "未接收", missingLabel) else { return false }
        let since = sends.filter { $0.action == "send" && $0.created > lost.created }
        return since.isEmpty || now - lost.created < 3_600_000 && !since.contains { words($0) == words(lost) }
    }.sorted { $0.created > $1.created }
}

/// 「上一条「帮我把周报的第三段…」没发出去：…」: which one it was, by its first words.
public func unsentWords(_ record: Submission) -> String {
    let english = Labels.english, words = DeskWords.oneLine(record.text), start = String(words.prefix(english ? 28 : 12))
    let name = words.isEmpty ? "" : start + (start.count < words.count ? "…" : "")
    let why = record.label == missingLabel ? Labels.pick(missingLabel, english: "the computer didn’t receive it") : notesOf(record)[sendErrorNote].string()
    let said = english ? (name.isEmpty ? "Your last message wasn’t sent" : "Your message “\(name)” wasn’t sent")
        : "上一条" + (name.isEmpty ? "" : "「\(name)」") + "没发出去"  // english: the line before
    return why.isEmpty ? said : said + (english ? ": " : "：") + why
}

/// Where a message stands, said under its bubble and nowhere else.
public func sendWords(_ record: Submission, _ assistant: String, seconds: Int) -> String {
    let english = Labels.english
    if record.label == "提交中" {
        if seconds < 2 { return english ? "Handing to \(assistant)…" : "正在交给 \(assistant)…" }
        return english ? "Handing to \(assistant)… \(seconds) s" : "正在交给 \(assistant)… \(seconds) 秒"
    }
    if labelled(record, "已接收") { return english ? "The computer has it" : "电脑收到了" }
    if labelled(record, "已排队") { return english ? "Goes in when this turn is over" : "这一轮做完再给它" }
    if labelled(record, unknownReceiptLabel) { return english ? "Not known yet whether the computer got it" : "还不知道电脑收到没有" }
    return record.label
}

/// Nobody knows whether the computer got it: what can be done about that stands under its bubble too.
public func inDoubt(_ record: Submission) -> Bool { record.action == "send" && labelled(record, unknownReceiptLabel) }

/// When the computer took this send, on the computer's own clock (milliseconds); the phone's own time of sending
/// when the computer did not say (an older computer).
private func sendBase(_ record: Submission) -> Int64 {
    let accepted = notesOf(record)[acceptedAtNote].int64()
    return accepted > 0 ? accepted : record.created
}

private func notesOf(_ record: Submission) -> JSONValue {
    (try? JSONValue.parse(Data(record.body.utf8))) ?? [:]
}

/// Whether the first row of the page came after this send: by the record's position for Claude, as in [matches], and
/// otherwise by the computer's time, with the two minutes [matches] gives a phone's own clock.
private func pageBegins(_ messages: [Message], after record: Submission) -> Bool {
    let notes = notesOf(record)
    if record.app == "claude", notes[claudeOffsetNote].double() > 0, let order = messages.first?.order {
        return order > notes[claudeOffsetNote].double()
    }
    guard let first = messages.lazy.compactMap(writtenAt).first else { return false }
    return first > Double(sendBase(record)) / 1000 + (notes[acceptedAtNote].double() > 0 ? 1 : 120)
}

/// A Claude/DeepSeek user message that is this send: the same words (after any picture marks), and then:
/// - Claude, with the record's position when the send went out: the message came after it. No time comparison at
///   all — both clocks are this computer's, but the record's time can be a couple of seconds earlier than the phone
///   thinks it sent (11-01: a picture came into the record 2.6 s after Enter and still looked older).
/// - otherwise, when the computer said when it took the send: no earlier than five seconds before that.
/// - and with an older computer that says neither: no earlier than two minutes before the phone's own clock.
private func matches(_ message: Message, _ record: Submission) -> Bool {
    // DeepSeek appends "\n[1 张图片]" to the record; the phone's send has only the words. Without this, the send
    // never matches and stays under the record's own row as a second, faded copy (10-30).
    // 11-16: Claude's record may hold other words than the phone's (a quote, 请查看这些图片。, a cut at 6000
    // characters). The computer said what it wrote when it took the send; that is what to look for.
    let notes = notesOf(record)
    let written = notes[claudeCheckTextNote].string()
    let words = squeezed(wordsIgnoringPictureMarks(message.text))
    guard !words.isEmpty, words == squeezed(written.isEmpty ? record.text : written) else { return false }
    if record.app == "claude", notes[claudeOffsetNote].double() > 0, let order = message.order {
        return order > notes[claudeOffsetNote].double()
    }
    guard let written = writtenAt(message) else { return false }
    let accepted = notes[acceptedAtNote].double()
    if accepted > 0 {
        return written >= accepted / 1000 - 5
    }
    return written >= Double(record.created) / 1000 - 120
}
