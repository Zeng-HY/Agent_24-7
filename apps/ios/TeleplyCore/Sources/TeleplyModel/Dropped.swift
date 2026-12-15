import Foundation

// 12-15: files dragged into a conversation from another app. Pure rules, so they build and test on Windows too;
// the app works out the types (UniformTypeIdentifiers is not here).

/// One drop takes at most this many files (Android PHONE_FILES, web MAX_PHONE).
public let dropMost = 10

/// Whether a dragged item is a file to attach: a folder is not; one with a name is (a file from 文件, a photo);
/// one without a name is only when it carries data that is not text or a link (selected text is left to the input).
public func isDroppedFile(suggestedName: String?, isFolder: Bool, hasNonTextData: Bool) -> Bool {
    if isFolder { return false }
    if let suggestedName, !suggestedName.isEmpty { return true }
    return hasNonTextData
}

/// The name a dropped file keeps: the sender's suggested name with the copy's extension added when it has none or
/// another one, and no / or : in it; the copy's own name when nothing was suggested.
public func droppedName(_ suggested: String?, fileName: String) -> String {
    guard let suggested, !suggested.isEmpty else { return fileName }
    let clean = suggested.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    let ext = (fileName as NSString).pathExtension
    if ext.isEmpty || (clean as NSString).pathExtension.lowercased() == ext.lowercased() { return clean }
    return clean + "." + ext
}
