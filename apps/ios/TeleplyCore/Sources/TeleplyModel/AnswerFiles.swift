import Foundation

/// A file an answer names (file-preview design §5.1), as the computer lists it. `view` picks how the file page shows
/// it (`image`, `svg`, `code`, …); `version` is the `v` its addresses carry; `texts` are the words a `code` or `path`
/// file was found as, so that the words themselves can open it; `via` says how it was found (link, image, presented,
/// code, path, …), which decides whether it goes in the file strip. Null [Message.files] is an older computer.
public struct FileRef: Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var path: String
    public var kind: String
    public var view: String
    public var size: Int64
    /// The computer's modification time in milliseconds, when it gave one; with [size] it makes a version for an older
    /// computer that sends no `v` (§7).
    public var modified: Int64
    public var state: String
    public var version: String
    public var width: Int
    public var height: Int
    public var thumb: Bool
    public var line: Int
    public var lang: String
    public var texts: [String]
    public var via: [String]
    public var preview: String

    public init(id: String, name: String = "", path: String = "", kind: String = "", view: String = "",
                size: Int64 = 0, modified: Int64 = 0, state: String = "", version: String = "", width: Int = 0,
                height: Int = 0, thumb: Bool = false, line: Int = 0, lang: String = "", texts: [String] = [],
                via: [String] = [], preview: String = "") {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
        self.view = view
        self.size = size
        self.modified = modified
        self.state = state
        self.version = version
        self.width = width
        self.height = height
        self.thumb = thumb
        self.line = line
        self.lang = lang
        self.texts = texts
        self.via = via
        self.preview = preview
    }

    /// A picture that can be drawn where the answer put it (§6.1): an image or SVG the computer can make a thumb of.
    public var picture: Bool { thumb && (view == "image" || view == "svg") }

    /// The version a kept copy is filed under (§7): `v`, else size and modification time, else nothing.
    public var stableVersion: String? { fileVersion(version: version, size: size, modified: modified) }

    /// The entry a file page reads: the same keys the conversation's file list gives, plus what the answer side needs
    /// (`texts`, `via`), which the page leaves alone.
    public var pageJSON: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "name": .string(name), "path": .string(path), "kind": .string(kind),
            "view": .string(view), "size": .number(Double(size)), "state": .string(state), "v": .string(version),
        ]
        if modified > 0 { fields["modified"] = .number(Double(modified)) }
        if width > 0 { fields["w"] = .number(Double(width)) }
        if height > 0 { fields["h"] = .number(Double(height)) }
        if thumb { fields["thumb"] = true }
        if line > 0 { fields["line"] = .number(Double(line)) }
        if !lang.isEmpty { fields["lang"] = .string(lang) }
        if !preview.isEmpty { fields["preview"] = .string(preview) }
        if !texts.isEmpty { fields["texts"] = .array(texts.map { .string($0) }) }
        if !via.isEmpty { fields["via"] = .array(via.map { .string($0) }) }
        return .object(fields)
    }
}

/// A link that looked like a file but cannot be given (file-preview design §5.1, 6.4). [href] is the address as the
/// answer wrote it, [reason] one of the design's reasons, [text] the computer's own words when it gave any.
public struct FileNote: Sendable, Equatable, Identifiable {
    public let href: String
    public let reason: String
    public let text: String

    public init(_ href: String, _ reason: String, _ text: String = "") {
        self.href = href
        self.reason = reason
        self.text = text
    }

    public var id: String { href + "\u{1F}" + reason + "\u{1F}" + text }
    public var short: String { fileNoteShort(reason) }
    public var full: String { fileNoteFull(reason, text) }
}

/// One file row of an answer, read the way Android parses it: a missing key is its default.
public func parseFileRef(_ json: JSONValue) -> FileRef {
    FileRef(id: json["id"].string(), name: json["name"].string(), path: json["path"].string(),
            kind: json["kind"].string(), view: json["view"].string(), size: json["size"].int64(),
            modified: json["modified"].int64(), state: json["state"].string(), version: json["v"].string(),
            width: json["w"].int(), height: json["h"].int(), thumb: json["thumb"].bool(), line: json["line"].int(),
            lang: json["lang"].string(), texts: json["texts"].array.map { $0.string() },
            via: json["via"].array.map { $0.string() }, preview: json["preview"].string())
}

public func parseFileNote(_ json: JSONValue) -> FileNote {
    FileNote(json["href"].string(), json["reason"].string(), json["text"].string())
}

/// The short grey note after a link, §6.1: the design's reason in a few words.
public func fileNoteShort(_ reason: String, language: String = Labels.language) -> String {
    let english = language.hasPrefix("en")
    switch reason {
    case "missing": return english ? "File deleted" : "文件已删除"
    case "changed": return english ? "File just changed" : "文件刚改过"
    case "not_found": return english ? "File not found" : "找不到文件"
    case "not_local": return english ? "Network location" : "网络位置"
    case "denied": return english ? "Not allowed" : "不开放"
    case "folder": return english ? "This is a folder" : "这是文件夹"
    case "too_large": return english ? "File too large" : "文件太大"
    case "unsupported": return english ? "Can’t show this file" : "不能直接显示"
    case "decode": return english ? "Can’t read the encoding" : "读不出编码"
    case "offline": return english ? "Computer offline" : "电脑离线"
    case "old_pc": return english ? "Older computer app" : "电脑端版本较旧"
    case "local_web": return english ? "Computer’s own address" : "电脑本机网址"
    default: return english ? "Unavailable" : "给不了"
    }
}

/// The whole reason, in the design's own words (§6.4), for the dialog a grey note opens.
public func fileNoteFull(_ reason: String, _ text: String = "", language: String = Labels.language) -> String {
    let english = language.hasPrefix("en")
    switch reason {
    case "missing": return english ? "The file was moved or deleted" : "文件已移动或删除"
    case "changed": return english ? "The file just changed; reopen it to see the new version" : "文件刚改过，重新打开就是新的"
    case "not_found": return english ? "This file wasn’t found on the computer (the answer gave a relative path, and it isn’t in the conversation folder)" : "电脑上没找到这个文件（回答写的是相对位置，在对话文件夹里没找到）"
    case "not_local": return english ? "The file is on a network location or another computer; Teleply only reads this computer’s own disk" : "文件在网络位置或别的电脑上，遥应只读这台电脑自己的磁盘"
    case "denied": return english ? "For safety, Teleply won’t let the phone read this file (it may hold keys or sign-in details)" : "出于安全，遥应不让手机读这个文件（可能含密钥或登录信息）"
    case "folder": return english ? "This is a folder; open it in Files on the Computer" : "这是文件夹，可以在「电脑上的文件」里看"
    case "too_large": return text.isEmpty ? (english ? "The file is too large to show on the phone; save it or open it in another app" : "文件太大，超过手机上直接看的上限；可以保存或用其他应用打开") : text
    case "unsupported": return english ? "The phone can’t show this kind of file; save it or open it in another app" : "这种文件手机上不能直接显示；可以保存或用其他应用打开"
    case "decode": return english ? "The text encoding of this file can’t be read; save it and open it in another app" : "读不出这个文件的文字编码；可以保存后用其他应用打开"
    case "offline": return english ? "The computer is offline; try again when it’s back" : "电脑离线，连上后再试"
    case "old_pc": return english ? "The computer app is older; update to dev.55 or later to view this" : "电脑端版本较旧，更新到 dev.55 或以后才能看"
    case "local_web": return english ? "This is the computer’s own address; the phone can’t open it" : "这是电脑本机的网址，手机打不开"
    default: return text.isEmpty ? (english ? "This file can’t be shown right now" : "这个文件现在给不了") : text
    }
}

/// The schemes a link of an answer carries on screen. A file entry is the very row the computer listed (§5.1), so the
/// page opens with it instead of reading the conversation's whole file list first; a grey note's link shows its whole
/// reason (§6.4). Both carry their data %-escaped, so no address or file name is ever mistaken for a scheme's syntax.
private let itemScheme = "teleply-item:"
private let whyScheme = "teleply-why:"

public func answerItemLink(_ file: FileRef) -> String {
    guard !file.id.isEmpty, let data = try? file.pageJSON.encoded() else { return itemScheme }
    let text = String(decoding: data, as: UTF8.self)
    return itemScheme + (text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
}

public func answerItem(_ url: URL) -> FileRef? {
    let text = url.absoluteString
    guard text.hasPrefix(itemScheme) else { return nil }
    guard let decoded = String(text.dropFirst(itemScheme.count)).removingPercentEncoding,
          let data = decoded.data(using: .utf8), let json = try? JSONValue.parse(data), json.isObject else { return nil }
    let file = parseFileRef(json)
    return file.id.isEmpty ? nil : file
}

public func answerNoteLink(_ note: FileNote) -> String {
    let json: JSONValue = ["href": .string(note.href), "reason": .string(note.reason), "text": .string(note.text)]
    guard let data = try? json.encoded() else { return whyScheme }
    let text = String(decoding: data, as: UTF8.self)
    return whyScheme + (text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
}

public func answerNote(_ url: URL) -> FileNote? {
    let text = url.absoluteString
    guard text.hasPrefix(whyScheme) else { return nil }
    guard let decoded = String(text.dropFirst(whyScheme.count)).removingPercentEncoding,
          let data = decoded.data(using: .utf8), let json = try? JSONValue.parse(data), json.isObject else { return nil }
    return parseFileNote(json)
}

/// The file a link in an answer names: the link's path folded as [normalizePath] and compared with each `path`
/// (slashes and case do not matter, §5.1). Nil when the link is not a path at all or nothing matches.
public func fileForLink(_ files: [FileRef], _ destination: String) -> FileRef? {
    guard let path = MarkdownReader.localPath(destination) else { return nil }
    let wanted = normalizePath(path)
    return files.first { !$0.id.isEmpty && !$0.path.isEmpty && normalizePath($0.path) == wanted }
}

/// The file an `![…](…)` in an answer draws in place: an image or SVG the computer can make a thumb of (§6.1).
public func pictureForImage(_ files: [FileRef], _ destination: String) -> FileRef? {
    fileForLink(files, destination).flatMap { $0.picture ? $0 : nil }
}

/// The note that says why a link cannot be given: its `href`, %-decoded, equals the link's (§5.1).
public func noteForLink(_ notes: [FileNote], _ destination: String) -> FileNote? {
    let wanted = decodedHref(destination)
    if let exact = notes.first(where: { decodedHref($0.href) == wanted }) { return exact }
    let folded = { (href: String) in decodedHref(href).replacingOccurrences(of: "\\", with: "/") }
    return notes.first { folded($0.href) == folded(wanted) }
}

private func decodedHref(_ href: String) -> String { href.removingPercentEncoding ?? href }

/// `#…`, `mailto:` and the rest: the words show, but they are not a link the app can open (§6.1).
public func plainLink(_ destination: String) -> Bool {
    if destination.hasPrefix("#") { return true }
    guard let scheme = URLComponents(string: destination)?.scheme?.lowercased() else { return true }
    return scheme != "http" && scheme != "https"
}

/// A web address on the computer itself (`localhost`, `127.0.0.1`, `[::1]`): it says so after the words (§6.1).
public func localWebLink(_ destination: String) -> Bool {
    guard let parts = URLComponents(string: destination), let scheme = parts.scheme?.lowercased(),
          scheme == "http" || scheme == "https" else { return false }
    let host = (parts.host ?? "").lowercased()
    return ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
}

/// An address that looks like a file on the computer, even though [MarkdownReader.localPath] did not match it: a
/// relative path with slashes, `/D:/…`, `file:` or `~`. An older computer says （链接未开放） after such a link, as
/// 0.9.0 did; `#…`, `mailto:` and other protocols are plainly not files and stay without it (§6.1).
public func fileLikeLink(_ destination: String) -> Bool {
    if destination.hasPrefix("#") { return false }
    let lower = destination.lowercased()
    if lower.hasPrefix("mailto:") { return false }
    if lower.hasPrefix("file:") { return true }
    if destination.hasPrefix("~") { return true }
    if destination.range(of: #"^/[A-Za-z]:[\\/]"#, options: .regularExpression) != nil { return true }
    // Any other scheme names something that is not a path (http is handled before this is asked).
    if URLComponents(string: destination)?.scheme != nil { return false }
    return destination.contains("/") || destination.contains("\\")
}

/// The thumbnail width for a bubble that is [pixels] wide: 640 up to there, 1280 past it (§6.3, §7). In pixels, not
/// points: a 411 pt phone at 3× draws a bubble over 1,000 px wide, where 640 would be soft.
public func pictureWidth(_ pixels: Double) -> Int { pixels <= 640 ? 640 : 1280 }

/// What a thumbnail is actually asked for: the strip's 320, the text's 640 / 1280, or the viewer's 1280 / 2048 / 4096
/// (§5.3 accepts these widths).
public func answerThumbWidth(_ pixels: Int) -> Int {
    if pixels <= 320 { return 320 }
    if pixels <= 640 { return 640 }
    if pixels <= 1280 { return 1280 }
    if pixels <= 2048 { return 2048 }
    return 4096
}

extension DeskMade {
    /// A deliverable may already have an opaque file ID in this answer. Require a
    /// unique path. Only Windows drive paths permit changes in case and slash.
    public func matchingFile<T>(in entries: [T], pathOf: (T) -> String) -> T? {
        guard !rest, !path.isEmpty else { return nil }
        let exact = entries.filter { pathOf($0) == path }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        guard path.dropFirst().first == ":" else { return nil }
        let wanted = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        let matches = entries.filter { pathOf($0).replacingOccurrences(of: "\\", with: "/").lowercased() == wanted }
        return matches.count == 1 ? matches.first : nil
    }

    public func reference(in files: [FileRef]) -> FileRef? {
        guard let ref = matchingFile(in: files, pathOf: { $0.path }),
              !ref.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ref
    }
}

/// The ways a file reaches the strip: linked, cited or sent by an agent, not a path written in code (§6.1).
public let fileStripVias: Set<String> = ["link", "citation", "presented", "tool"]

/// At most this many files under one answer, a line each with the whole name (12-23); more say 还有 N 个.
public let fileStripMax = 5

/// The files under an answer (§6.1, second point): those from link, citation, presented or tool, by `id` deduplicated
/// in the order the computer listed them, without the pictures drawn where the answer put them ([drawn]). `code` and
/// `path` files are left out on purpose: their words open them, and a code answer would otherwise end in cards.
public func fileStripFiles(_ message: Message, drawn: Set<String> = []) -> [FileRef] {
    guard let files = message.files else { return [] }
    var seen = Set<String>()
    return files.filter { file in
        !file.id.isEmpty && !drawn.contains(file.id)
            && (file.via.isEmpty || file.via.contains { fileStripVias.contains($0) })
    }.filter { seen.insert($0.id).inserted }
}

/// How many files the strip does not show: 还有 N 个.
public func fileStripExtra(_ files: [FileRef]) -> Int { max(files.count - fileStripMax, 0) }

/// The ids of the pictures the answer draws in place: each `![…](…)` matched with the files. The test is by Markdown
/// node, not by searching the words for `![`: an image's alt text never contains it, and a code sample does.
public func drawnPictureIDs(_ message: Message) -> Set<String> {
    guard message.files != nil else { return [] }
    var ids = Set<String>()
    collectPictures(MarkdownReader.answerBlocks(message.text, files: message.files, notes: message.fileNotes), into: &ids)
    return ids
}

/// The pictures of one answer in the order it shows them (§6.2): those drawn in its words first, then the picture
/// cards under it, by `id` once. The viewer pages through them with 2/5 at the top.
public func messagePictures(_ message: Message) -> [FileRef] {
    guard let files = message.files, !files.isEmpty else { return [] }
    var out: [FileRef] = []
    var seen = Set<String>()
    func add(_ file: FileRef) {
        guard !file.id.isEmpty, seen.insert(file.id).inserted else { return }
        out.append(file)
    }
    func walk(_ blocks: [MarkdownBlock]) {
        for block in blocks {
            switch block {
            case .pictureParagraph(let pieces):
                for piece in pieces {
                    if case .picture(let file) = piece { add(file) }
                }
            case .quote(let children):
                walk(children)
            case .callout(_, let children):
                walk(children)
            case .list(_, _, let items):
                for item in items { walk(item) }
            default:
                break
            }
        }
    }
    walk(MarkdownReader.answerBlocks(message.text, files: files, notes: message.fileNotes))
    for file in fileStripFiles(message, drawn: drawnPictureIDs(message)) where file.picture { add(file) }
    return out
}

private func collectPictures(_ blocks: [MarkdownBlock], into ids: inout Set<String>) {
    for block in blocks {
        switch block {
        case .pictureParagraph(let pieces):
            for piece in pieces {
                if case .picture(let file) = piece { ids.insert(file.id) }
            }
        case .quote(let children):
            collectPictures(children, into: &ids)
        case .callout(_, let children):
            collectPictures(children, into: &ids)
        case .list(_, _, let items):
            for item in items { collectPictures(item, into: &ids) }
        default:
            break
        }
    }
}

/// The words of a `code` or `path` file (§5.1 `texts`): each as the answer wrote it becomes a link to that file. Words
/// already inside another link stay as that link: one piece of text never carries two targets.
public func linkingFileTexts(_ runs: [InlineRun], files: [FileRef]?) -> [InlineRun] {
    guard let files, !runs.isEmpty else { return runs }
    var result = runs
    for file in files {
        for words in file.texts where !words.isEmpty {
            let text = result.map(\.text).joined()
            var search = text.startIndex
            while let found = text.range(of: words, range: search..<text.endIndex) {
                let lower = text.distance(from: text.startIndex, to: found.lowerBound)
                let upper = lower + text[found].count
                if let linked = linkCharacters(result, lower..<upper, url: answerItemLink(file)) { result = linked }
                search = found.upperBound
            }
        }
    }
    return result
}

/// [runs] with [range] linked, split at its ends; nil when any covered word already has a link.
private func linkCharacters(_ runs: [InlineRun], _ range: Range<Int>, url: String) -> [InlineRun]? {
    var bounds: [(Int, Int)] = []
    var at = 0
    for run in runs {
        let next = at + run.text.count
        bounds.append((at, next))
        at = next
    }
    guard range.lowerBound >= 0, range.upperBound <= at, range.lowerBound < range.upperBound else { return nil }
    for (index, run) in runs.enumerated()
    where bounds[index].0 < range.upperBound && bounds[index].1 > range.lowerBound && (run.link != nil || run.math != nil) {
        return nil
    }
    var out: [InlineRun] = []
    for (index, run) in runs.enumerated() {
        let (low, high) = bounds[index]
        let start = max(low, range.lowerBound)
        let end = min(high, range.upperBound)
        guard start < end else {
            out.append(run)
            continue
        }
        let text = run.text
        let first = text.index(text.startIndex, offsetBy: start - low)
        let last = text.index(text.startIndex, offsetBy: end - low)
        if start > low { out.append(run.copy(String(text[text.startIndex..<first]))) }
        out.append(run.copy(String(text[first..<last]), link: url))
        if end < high { out.append(run.copy(String(text[last..<text.endIndex]))) }
    }
    return out
}

private extension InlineRun {
    func copy(_ text: String, link: String? = nil) -> InlineRun {
        InlineRun(text, bold: bold, italic: italic, code: code, strike: strike, link: link ?? self.link, muted: muted, math: math)
    }
}
