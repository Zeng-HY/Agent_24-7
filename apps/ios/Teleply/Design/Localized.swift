import Foundation
import SwiftUI
import TeleplyModel

/// 0.6.5: for words chosen at run time (`device.connectable ? "在线" : "离线"`) and custom controls that take a String;
/// SwiftUI localizes a literal by itself, but a String it is handed later would stay Chinese.
func L(_ key: String) -> String {
    NSLocalizedString(key, bundle: .main, comment: "")
}

/// The same key as a SwiftUI key, for a `Text`/`Button` whose words are chosen at run time: `Text(LK(word))` asks
/// the String Catalog, while `Text(word)` would show the String verbatim.
func LK(_ key: String) -> LocalizedStringKey {
    LocalizedStringKey(key)
}

/// A whole sentence from the catalog with its values filled in: `Text(LF("查看 %@", name))`. Use this for words
/// built at run time (a count, a name, a computer's reply), so the sentence is one key instead of pieces.
func LF(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), arguments: arguments)
}

/// A notice or a reason in the phone's language. The model puts some together out of a fixed beginning and a reason, which the
/// catalog knows only apart; and a reason may come without the full stop that the catalog has.
func said(_ sentence: String) -> String {
    let exact = L(sentence)
    if exact != sentence { return exact }
    for start in ["没改成：", "没归档：", "没恢复：", "没改名：", "还没发出，草稿还在："] where sentence.hasPrefix(start) {
        let head = L(start), rest = said(String(sentence.dropFirst(start.count)))
        return head + (head.hasSuffix("：") || head.hasSuffix(" ") ? "" : " ") + rest
    }
    let claude = "Claude："
    if sentence.hasPrefix(claude) {
        return Labels.pick(claude, english: "Claude: ") + said(String(sentence.dropFirst(claude.count)))
    }
    let whole = sentence + "。", full = L(whole)
    guard full != whole else { return sentence }
    return full.hasSuffix(".") ? String(full.dropLast()) : full
}

/// The line a 核对 leaves: its fixed sentences are catalog keys; "已核对：" plus a receipt label (which the model has
/// already put into the phone's language) becomes one sentence too.
func checkResultSentence(_ note: String) -> String {
    let exact = L(note)
    if exact != note { return exact }
    let prefix = "已核对："
    if note.hasPrefix(prefix) { return LF("已核对：%@", String(note.dropFirst(prefix.count))) }
    return note
}
