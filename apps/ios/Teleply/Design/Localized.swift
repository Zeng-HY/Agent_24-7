import Foundation
import SwiftUI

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

/// The line a 核对 leaves: its fixed sentences are catalog keys; "已核对：" plus a receipt label (which the model has
/// already put into the phone's language) becomes one sentence too.
func checkResultSentence(_ note: String) -> String {
    let exact = L(note)
    if exact != note { return exact }
    let prefix = "已核对："
    if note.hasPrefix(prefix) { return LF("已核对：%@", String(note.dropFirst(prefix.count))) }
    return note
}
