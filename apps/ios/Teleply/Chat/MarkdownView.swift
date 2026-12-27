import SwiftUI
import TeleplyModel

/// Parsed texts, so that a redraw or scrolling back does not parse again (Android MarkdownCache). Bounded by the
/// text kept, about 4 MB, not by a count: a long page (60 records with many steps) is more than the 64 texts kept
/// before, and with the oldest going first every redraw parsed the whole page again (10-27). The least recently used
/// go first.
@MainActor
private enum MarkdownCache {
    private static let room = 4 * 1024 * 1024
    private static var entries: [String: (blocks: [MarkdownBlock], used: Int)] = [:]
    private static var kept = 0
    private static var clock = 0

    static func blocks(_ source: String, files: [FileRef]? = nil, notes: [FileNote] = [],
                       resources: Bool = false, math: Bool = true) -> [MarkdownBlock] {
        let key = cacheKey(source, files, notes, resources, math)
        clock += 1
        if let hit = entries[key] {
            entries[key]?.used = clock
            return hit.blocks
        }
        let parsed = MarkdownReader.answerBlocks(source, files: files, notes: notes, resources: resources, math: math)
        let size = key.utf8.count
        guard size <= room / 4 else { return parsed }
        entries[key] = (parsed, clock)
        kept += size
        if kept > room { trim() }
        return parsed
    }

    /// One text with an older computer's answer is the key; with a computer's files, what the drawings and links rest on
    /// is part of it, so a file that changed its `v` is parsed again. A Markdown file's reading view is another key.
    private static func cacheKey(_ source: String, _ files: [FileRef]?, _ notes: [FileNote], _ resources: Bool, _ math: Bool) -> String {
        let source = (math ? "1" : "0") + source
        guard let files else { return resources ? source + "\u{1F}resources" : source }
        var key = source + "\u{1F}files"
        for file in files {
            key += "\u{1F}\(file.id)|\(file.path)|\(file.version)|\(file.view)|\(file.thumb ? 1 : 0)|\(file.kind)"
            key += "|" + file.texts.joined(separator: "\u{1E}")
        }
        key += "\u{1F}notes"
        for note in notes { key += "\u{1F}\(note.href)|\(note.reason)" }
        return key
    }

    /// Drops the least recently used texts until a quarter of the room is free, so this runs once in many misses.
    private static func trim() {
        for (source, _) in entries.sorted(by: { $0.value.used < $1.value.used }) {
            guard kept > room * 3 / 4 else { break }
            entries[source] = nil
            kept -= source.utf8.count
        }
    }
}
/// How a message's text looks: answers 16 pt at line height 1.7; links and inline code take the colours the
/// surface needs (the blue user bubble has its own).
struct MarkdownLook {
    var link = Palette.accent
    var code = Palette.codeFill
    var onBubble = false
}

/// Native Markdown blocks in the web's reading style (spec 4.3, 8.3; Android Markdown.kt): headings, paragraphs,
/// code panels, quotes, lists, tables and rules. HTML stays text and is never run. With the answer's `files` (§5.1), a
/// picture the computer can thumb is drawn in place and a link opens that very entry; without them (an older computer)
/// the text is exactly 0.9.0's.
struct MarkdownView: View {
    let source: String
    var look = MarkdownLook()
    /// Answers take the reading width; a bubble hugs its text.
    var fill = true
    /// The answer's files and the reasons for those it cannot give (§5.1, §6.4); nil is an older computer.
    var files: [FileRef]? = nil
    var notes: [FileNote] = []
    /// How a picture in the text is fetched: its entry and a width, as thumb bytes (§6.1).
    var thumb: ((FileRef, Int) async -> Data?)? = nil
    /// A tap on a picture opens the answer's pictures at that one (§6.2); nil keeps the file page's own link.
    var openPicture: ((FileRef) -> Bool)? = nil
    /// A Markdown file's reading view: relative pictures are fetched from the file's own folder (§5.6).
    var resources = false
    var resource: ((String) async -> Data?)? = nil
    var math = true
    var passages: Passages? = nil

    var body: some View {
        let blocks = MarkdownCache.blocks(source, files: files, notes: notes, resources: resources, math: math)
        passages?.blocks = blocks
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block, first: index == 0, look: look, files: files, notes: notes,
                                  thumb: thumb, openPicture: openPicture, resource: resource, passages: passages, index: index)
                    .passageHeight(passages, index)
            }
        }
        .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
    }
}

/// Inline runs as styled text: bold, italic, code, strikethrough and links that open in the browser or, with an
/// answer's files, that very file's page. A code or path file's words become links too (§5.1 `texts`); words already
/// in a link keep that one. The page's font applies, so it grows with the system text size.
func styledText(_ runs: [InlineRun], look: MarkdownLook, files: [FileRef]? = nil) -> AttributedString {
    var result = AttributedString()
    for run in linkingFileTexts(runs, files: files) {
        var piece = AttributedString(run.text)
        var intent: InlinePresentationIntent = []
        if run.bold { intent.insert(.stronglyEmphasized) }
        if run.italic { intent.insert(.emphasized) }
        if run.code { intent.insert(.code) }
        if run.strike { intent.insert(.strikethrough) }
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        if run.code { piece.backgroundColor = look.code }
        if let link = run.link, let url = URL(string: link) {
            piece.link = url
        }
        if run.muted { piece.foregroundColor = Palette.muted }
        else if run.link != nil { piece.foregroundColor = look.link }
        result += piece
    }
    return result
}

private struct InlineRunsText: View {
    let runs: [InlineRun]
    let look: MarkdownLook
    let files: [FileRef]?
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 16

    var body: some View {
        if runs.contains(where: { $0.math != nil }) {
            mixedText.accessibilityLabel(Text(verbatim: runs.plain))
        } else {
            Text(styledText(runs, look: look, files: files))
        }
    }

    private var mixedText: Text {
        var segments: [Text] = []
        var chunk: [InlineRun] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            segments.append(Text(styledText(chunk, look: look)))
            chunk.removeAll()
        }
        for run in linkingFileTexts(runs, files: files) {
            guard let tex = run.math else {
                chunk.append(run)
                continue
            }
            flush()
            if let rendered = MathImageCache.render(tex, fontSize: fontSize, dark: scheme == .dark, onBubble: look.onBubble) {
                segments.append(Text(Image(uiImage: rendered.image)).baselineOffset(-rendered.descent))
            } else {
                segments.append(Text(verbatim: run.text).font(.system(size: fontSize, design: .monospaced)))
            }
        }
        flush()
        return segments.reduce(Text("")) { Text("\($0)\($1)") }
    }
}

private extension View {
    /// A file, a bubble and nested blocks have no passage of their own.
    @ViewBuilder
    func passageHeight(_ passages: Passages?, _ index: Int, part: Int? = nil) -> some View {
        if let passages {
            onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if let part {
                    passages.parts[index, default: [:]][part] = height
                } else {
                    passages.heights[index] = height
                }
            }
        } else {
            self
        }
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let first: Bool
    let look: MarkdownLook
    let files: [FileRef]?
    let notes: [FileNote]
    let thumb: ((FileRef, Int) async -> Data?)?
    let openPicture: ((FileRef) -> Bool)?
    let resource: ((String) async -> Data?)?

    var passages: Passages? = nil
    var index = 0

    var body: some View {
        switch block {
        case .heading(let level, let runs):
            Group {
                switch level {
                case 1: InlineRunsText(runs: runs, look: look, files: files).scaledFont(18, .semibold, relativeTo: .title3, lineHeight: 1.45)
                case 2: InlineRunsText(runs: runs, look: look, files: files).scaledFont(16, .semibold, relativeTo: .headline, lineHeight: 1.5)
                default: InlineRunsText(runs: runs, look: look, files: files).scaledFont(16, .semibold, relativeTo: .body, lineHeight: 1.7)
                }
            }
            .padding(.top, first ? 0 : 8)
            .accessibilityAddTraits(.isHeader)
        case .paragraph(let runs):
            InlineRunsText(runs: runs, look: look, files: files)
                .readingFont()
                .fixedSize(horizontal: false, vertical: true)
        case .pictureParagraph(let pieces):
            // A picture where the answer put it, with the words before and after it (§6.1).
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .words(let runs):
                        if !runs.isEmpty {
                            InlineRunsText(runs: runs, look: look, files: files)
                                .readingFont()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    case .picture(let file):
                        AnswerPicture(file: file, thumb: thumb, openPicture: openPicture)
                    case .resource(let source):
                        ResourcePicture(source: source, loader: resource)
                    }
                }
            }
        case .math(let tex, let raw):
            BlockMathView(tex: tex, raw: raw, onBubble: look.onBubble)
        case .code(let language, let text):
            CodePanel(label: language.isEmpty ? "代码" : language, code: text,
                      copyLabel: language.isEmpty ? L("复制代码") : LF("复制 %@ 代码", language))
        case .quote(let children):
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(Palette.line).frame(width: 3)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                        MarkdownBlockView(block: child, first: false, look: look, files: files, notes: notes, thumb: thumb, openPicture: openPicture, resource: resource)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        case .callout(let kind, let children):
            CalloutBlockView(kind: kind, children: children, look: look, files: files, notes: notes,
                             thumb: thumb, openPicture: openPicture, resource: resource)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(verbatim: ordered ? "\(start + index)." : "•")
                            .readingFont()
                            .frame(minWidth: 20, alignment: .leading)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.enumerated()), id: \.offset) { _, child in
                                MarkdownBlockView(block: child, first: false, look: look, files: files, notes: notes, thumb: thumb, openPicture: openPicture, resource: resource)
                            }
                        }
                    }
                    .passageHeight(passages, self.index, part: index)
                }
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows, passages: passages, index: index)
        case .rule:
            Rectangle().fill(Palette.line).frame(height: 1)
        case .html(let raw):
            // Native text, never executable HTML.
            Text(verbatim: raw)
                .smallBodyFont()
        }
    }
}

/// A table that scrolls sideways inside its own box; the message never moves sideways (B16). Cells are 200 pt,
/// wider with larger text; the header row has the panel colour.
private struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    var passages: Passages? = nil
    var index = 0
    @ScaledMetric(relativeTo: .subheadline) private var cell: CGFloat = 200

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                row(header, head: true).passageHeight(passages, index, part: 0)
                ForEach(Array(rows.enumerated()), id: \.offset) { n, values in
                    row(values, head: false).passageHeight(passages, index, part: n + 1)
                }
            }
        }
        .scrollIndicators(.automatic)
    }

    private func row(_ values: [String], head: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    Text(verbatim: value)
                        .smallBodyFont(head ? .semibold : .regular)
                        .foregroundStyle(Palette.ink)
                        .frame(width: min(cell, 320), alignment: .leading)
                        .padding(12)
                }
            }
            .background(head ? Palette.panel : Palette.page)
            Rectangle().fill(Palette.line).frame(height: 1)
        }
    }
}

/// Code and command panel (web .code-wrap; Android CodePanel): light grey, thin edge, 12 pt corners; a header with
/// the label, 原始行 / 自动换行 and 复制 that does not scroll. Wraps by default; 原始行 keeps lines and scrolls
/// sideways. 复制 always takes the complete original text (B16).
struct CodePanel: View {
    @Environment(HoldStage.self) private var stage: HoldStage?
    let label: String
    let code: String
    let copyLabel: String
    @State private var original = false
    @State private var copied = false

    var body: some View {
        let full = code.hasSuffix("\n") ? String(code.dropLast()) : code
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(L(label))
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(LK(original ? "自动换行" : "原始行")) {
                    guard stage?.tapsAllowed != false else { return }
                    stage?.unfolds()
                    original.toggle()
                }
                .noteFont()
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                Button(LK(copied ? "已复制" : "复制")) {
                    guard stage?.tapsAllowed != false else { return }
                    UIPasteboard.general.string = full
                    copied = true
                }
                .noteFont()
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .accessibilityLabel(Text(copyLabel))
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            Rectangle().fill(Palette.codeEdge).frame(height: 1)
            if original {
                ScrollView(.horizontal) {
                    Text(verbatim: full)
                        .codeFont()
                        .foregroundStyle(Palette.ink)
                        .fixedSize()
                        .padding(12)
                }
            } else {
                Text(verbatim: full)
                    .codeFont()
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .background(Palette.codeFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.codeEdge, lineWidth: 1))
    }
}

private struct CalloutBlockView: View {
    @Environment(\.colorScheme) private var scheme
    let kind: CalloutKind
    let children: [MarkdownBlock]
    let look: MarkdownLook
    let files: [FileRef]?
    let notes: [FileNote]
    let thumb: ((FileRef, Int) async -> Data?)?
    let openPicture: ((FileRef) -> Bool)?
    let resource: ((String) async -> Data?)?

    private var style: (label: String, bar: String, title: String, opacity: Double) {
        let dark = scheme == .dark
        switch kind {
        case .note: return (L("说明"), "3b82f6", dark ? "8ab4ff" : "2563eb", dark ? 0.11 : 0.06)
        case .tip: return (L("提示"), "10b981", dark ? "6ee7b7" : "059669", dark ? 0.11 : 0.06)
        case .important: return (L("重点"), "8b5cf6", dark ? "c4b5fd" : "7c3aed", dark ? 0.12 : 0.06)
        case .warning: return (L("注意"), "f59e0b", dark ? "fcd34d" : "d97706", dark ? 0.12 : 0.07)
        case .caution: return (L("风险提示"), "ef4444", dark ? "fca5a5" : "dc2626", dark ? 0.12 : 0.07)
        }
    }

    var body: some View {
        let style = self.style
        let bar = Palette.color(hex: style.bar) ?? .accentColor
        VStack(alignment: .leading, spacing: 0) {
            Text(style.label)
                .scaledFont(12.5, .semibold, relativeTo: .caption)
                .foregroundStyle(Palette.color(hex: style.title) ?? bar)
                .padding(.bottom, children.isEmpty ? 0 : 4)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                    MarkdownBlockView(block: child, first: index == 0, look: look, files: files, notes: notes,
                                      thumb: thumb, openPicture: openPicture, resource: resource)
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.leading, 17.5)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bar.opacity(style.opacity))
        .overlay(alignment: .leading) { Rectangle().fill(bar).frame(width: 3.5) }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
