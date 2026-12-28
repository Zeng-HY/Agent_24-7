import QuickLook
import SwiftUI
import TeleplyModel
import TeleplyState

/// What a file's state means, in the web's words (operationLabel).
func operationLabel(_ value: String) -> String {
    switch value {
    case "pending": return L("待回答")
    case "answered": return L("已回答")
    case "draft": return L("草稿")
    case "submitting", "creating", "dispatching": return L("正在提交，结果可核对")
    case "unconfirmed", "unknown": return L("结果待确认")
    case "accepted": return L("已接收")
    case "failed": return L("失败")
    case "current": return L("当前版本")
    case "updated": return L("文件已更新")
    case "missing": return L("文件缺失")
    default: return value
    }
}

/// 1.2 KB for 1,234 bytes.
func byteSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// 对话文件 (web files-ui.js; Android FilesPane): the files this conversation names, as they are now, or those one
/// message presented (查看成果文件). Which turn changed what is the timeline's 本轮差异 (spec 4.5, B12). With none,
/// a file can be picked from the computer instead (Android 1.0.2).
struct FilesSheet: View {
    let model: AppModel
    /// 从电脑选择文件: this sheet goes and the picker comes.
    var pickFromComputer: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let workspace = model.workspace
        let items = workspace.data["items"].array
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if workspace.paneBusy { ProgressView().frame(maxWidth: .infinity) }
                    if let error = workspace.paneError {
                        Text(L(error))
                            .noteFont()
                            .foregroundStyle(Palette.danger)
                    }
                    Text("这里打开的是文件现在的样子；某一轮改了什么，请从时间线里那一步的「本轮差异」进入。")
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                    if items.isEmpty && !workspace.paneBusy && workspace.paneError == nil {
                        Text("暂未识别到本对话的成果文件，可从电脑目录选择并保存到手机。")
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                        Button("从电脑选择文件", systemImage: "desktopcomputer", action: pickFromComputer)
                            .buttonStyle(PillStyle())
                    } else if !items.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.offset) { index, file in
                                if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 52) }
                                let missing = file["state"].string() == "missing"
                                Button {
                                    workspace.file(file)
                                } label: {
                                    HStack(spacing: 12) {
                                        FileTypeIcon(name: file["name"].string(), size: 24)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(file["name"].string())
                                                .bodyFont()
                                                .foregroundStyle(Palette.ink)
                                                .lineLimit(2)
                                            Text(operationLabel(file["state"].string()) + " · " + byteSize(file["size"].int64()))
                                                .captionFont()
                                                .foregroundStyle(Palette.muted)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Palette.muted)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .frame(minHeight: 56)
                                    .contentShape(Rectangle())
                                    .opacity(missing ? 0.45 : 1)
                                }
                                .buttonStyle(RowPressStyle(radius: 0, pressed: Palette.groupPressed))
                                .disabled(missing)
                            }
                        }
                        .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle("对话文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationBackground(Palette.sheet)
    }
}

/// A file's page (spec 4.5; web artifact-preview.js; Android FilePage), as WeChat shows a file (user 10-28: "无用边框
/// 太多了，不需要什么说明文字你就参考微信的这种设计，占全部位置，右上角放三个点"): the system back, the name, and ⋯ at
/// the top right with what can be done with the file; the file itself fills the rest. A PDF, and a Word, Excel or
/// PowerPoint file, a sound or a video up to 20 MB, as the phone shows them (PDFPreview, DocumentPreview); a picture
/// fitted to the page, larger in Quick Look; HTML as a page; Markdown to read; other text in a code panel. A file the
/// page does not show says what it is, with Quick Look when the system can show it. A download shows how far it got at
/// the bottom and can be stopped; a saved file can be opened from there for a moment. A computer file's ⋯ also adds it
/// to the message.
struct FilePage: View {
    let model: AppModel
    @State private var rendered = true
    @State private var quickLook: URL?
    @State private var saving: URL?
    @State private var sharing: URL?
    @State private var note: String?
    /// Where 保存到文件 put the last copy, to open it from there.
    @State private var saved: URL?
    /// The saved copy being looked at, while the system lets this app read it.
    @State private var reading: URL?
    /// A table's «查看原文»: the same text through the code page.
    @State private var tableSource = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let workspace = model.workspace
        let data = workspace.data
        let meta = data["meta"]
        let name = data["name"].string().isEmpty ? L("文件") : data["name"].string()
        let kind = meta["kind"].string()
        let view = data["view"].string()
        let lower = name.lowercased()
        let html = lower.hasSuffix(".html") || lower.hasSuffix(".htm")
        let text = workspace.fileText
        // A kept original (§7) stays in the cache; a temporary copy for an older computer goes with the page.
        let shownURL = workspace.previewFile ?? workspace.preview
        let picture = kind == "image" ? shownURL.flatMap { decodeThumbnail($0, maxPixel: pictureDecodeEdge) } : nil
        let codeLang = view == "text" ? "text" : codeLanguage(data["lang"].string(), name: name)
        Group {
            if view == "code" || view == "text" {
                VStack(spacing: 0) {
                    if !workspace.paneBusy {
                        CodeViewer(text: text, file: data, lang: codeLang,
                                   truncated: workspace.fileTextPaged ? false : workspace.fileTextTruncated,
                                   totalSize: workspace.fileTextTotalSize, dark: scheme == .dark,
                                   session: workspace.fileTextSession, paged: workspace.fileTextPaged,
                                   chunks: workspace.fileTextChunks)
                    }
                    FileChunkBar(state: workspace.fileTextBarState, loadMore: workspace.loadNextFileChunk,
                                 reload: workspace.reloadCurrentFile)
                }
            } else if view == "table" {
                if tableSource {
                    CodeViewer(text: text, file: data, lang: "text", truncated: workspace.fileTextTruncated,
                               totalSize: workspace.fileTextTotalSize, dark: scheme == .dark)
                } else {
                    TableViewer(text: text, truncated: workspace.fileTextTruncated,
                                totalSize: workspace.fileTextTotalSize)
                }
            } else if view == "audio" || view == "video" {
                MediaViewer(model: model, file: parseFileRef(data)) { copy { sharing = $0 } }
            } else if view == "archive" {
                ZipViewer(data: data)
            } else if let shown = shownURL, kind == "pdf" || kind == "download" {
                Group {
                    if kind == "pdf" {
                        PDFPreview(url: shown)
                    } else {
                        DocumentPreviewPage(url: shown, name: name, pdf: pdfVersion,
                                            busy: workspace.transferring,
                                            openPDF: { model.workspace.openAnswerFile($0) },
                                            share: { copy { sharing = $0 } },
                                            save: { copy { saving = $0 } })
                            .id(shown)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
            } else if let preview = shownURL, let picture {
                Button { quickLook = preview } label: {
                    Image(uiImage: picture)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("图片：\(name)，点按放大"))
            } else if html && rendered && !text.isEmpty {
                HtmlPreview(model: model, source: text, file: data)
                    .ignoresSafeArea(edges: .bottom)
                    .accessibilityLabel(Text(LF("网页预览：%@", name)))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        scrolled(name, picture: picture)
                    }
                    // Long text keeps a readable line length on an iPad; a phone is narrower anyway.
                    .frame(maxWidth: 900, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.page)
        .overlay(alignment: .bottom) { status() }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    actions(name, meta: meta)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel(Text("文件菜单"))
            }
        }
        .quickLookPreview($quickLook)
        .onChange(of: quickLook) {
            if quickLook == nil, let reading {
                reading.stopAccessingSecurityScopedResource()
                self.reading = nil
            }
        }
        .fileMover(isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } }), file: saving) { result in
            switch result {
            case .success(let url):
                saved = url
                note = LF("已保存到所选位置：%@", name)
            case .failure:
                note = "没保存"
            }
            saving = nil
        }
        .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
            if let sharing {
                ShareSheet(items: [sharing]) { done in note = done ? "已分享" : nil }
                    .presentationDetents([.medium, .large])
            }
        }
    }

    /// The answer's PDF of the same name, when this page was opened from an answer (design 4.1.3): 看 PDF 版 on the
    /// failure page. A file picked under 从电脑选择文件 has no answer behind it and looks none up.
    private var pdfVersion: FileRef? {
        let workspace = model.workspace
        guard !workspace.data["reference"].isObject else { return nil }
        let id = workspace.data["id"].string()
        guard !id.isEmpty else { return nil }
        let name = workspace.data["name"].string()
        for message in model.messages {
            guard let files = message.files, files.contains(where: { $0.id == id }) else { continue }
            guard let pdf = sameNamePDF(in: files, for: name) else { return nil }
            return pdf.id == id ? nil : pdf
        }
        return nil
    }

    /// ⋯: how to show the text of HTML or Markdown, then what to do with the file itself; its state and size above.
    @ViewBuilder
    private func actions(_ name: String, meta: JSONValue) -> some View {
        let workspace = model.workspace
        let lower = name.lowercased()
        let view = workspace.data["view"].string()
        let html = lower.hasSuffix(".html") || lower.hasSuffix(".htm")
        let markdown = lower.hasSuffix(".md") || lower.hasSuffix(".markdown")
        let busy = workspace.transferring || workspace.paneBusy
        Section(operationLabel(meta["state"].string()) + (meta.has("size") ? " · " + byteSize(meta["size"].int64()) : "")) {
            if view == "table" {
                Button(tableSource ? "查看表格" : "查看原文",
                       systemImage: tableSource ? "tablecells" : "chevron.left.forwardslash.chevron.right") { tableSource.toggle() }
            }
            if (html || markdown) && !workspace.fileText.isEmpty {
                Button(rendered ? "查看源码" : html ? "查看页面" : "阅读视图",
                       systemImage: rendered ? "chevron.left.forwardslash.chevron.right" : "doc.richtext") { rendered.toggle() }
            }
            Button("保存到文件", systemImage: "square.and.arrow.down") { copy { saving = $0 } }
                .disabled(busy)
            Button("分享", systemImage: "square.and.arrow.up") { copy { sharing = $0 } }
                .disabled(busy)
            if Self.quickLooks(lower) {
                Button("用快速查看打开", systemImage: "eye") { copy { quickLook = $0 } }
                    .disabled(busy)
            }
            if workspace.data["reference"].isObject {
                Button("添加到消息", systemImage: "plus.circle") { workspace.addComputerFile() }
                    .disabled(workspace.transferring)
            }
        }
    }

    /// What the page shows in its own scrolling: while it loads, what went wrong, the text, or a file it does not show.
    @ViewBuilder
    private func scrolled(_ name: String, picture: UIImage?) -> some View {
        let workspace = model.workspace
        if workspace.paneBusy { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
        if let error = workspace.paneError {
            Text(L(error))
                .noteFont()
                .foregroundStyle(Palette.danger)
        }
        if !workspace.fileText.isEmpty {
            fileWords(name)
        } else if !workspace.paneBusy && workspace.paneError == nil && picture == nil {
            unshown(name, size: workspace.data["meta"]["size"].int64())
        }
        if !workspace.fileNote.isEmpty {
            Text(L(workspace.fileNote))
                .noteFont()
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity)
        }
    }

    /// The text of the file: Markdown to read, everything else as it is written.
    @ViewBuilder
    private func fileWords(_ name: String) -> some View {
        let lower = name.lowercased()
        if rendered && (lower.hasSuffix(".md") || lower.hasSuffix(".markdown")) {
            markdownPage
        } else {
            CodePanel(label: name, code: model.workspace.fileText, copyLabel: "复制文件内容")
        }
    }

    /// Its relative pictures come from the file's own folder, where the computer can give them.
    private var markdownPage: MarkdownView {
        let workspace = model.workspace
        let text = workspace.fileText
        // Not "own ? { … } : nil" in one line: Xcode 26.6 and 27.1 both give up on that without saying why.
        guard workspace.data["view"].string() == "markdown" else { return MarkdownView(source: text, math: false) }
        return MarkdownView(source: text, resources: true, resource: {
            await workspace.previewResource(for: workspace.data, path: $0)
        }, math: false)
    }

    /// A file the page does not show: what it is, and Quick Look when the system can show it, else other apps.
    @ViewBuilder
    private func unshown(_ name: String, size: Int64) -> some View {
        let looks = Self.quickLooks(name.lowercased())
        let kind = model.workspace.data["kind"].string()
        let limit = WorkspaceModel.pagePreviewLimit(kind: kind, name: name)
        let why = unshownReason(kind: kind, size: size, limit: limit, looks: looks)
        VStack(spacing: 12) {
            FileTypeIcon(name: name, size: 72)
            Text(name)
                .bodyFont()
                .foregroundStyle(Palette.ink)
                .multilineTextAlignment(.center)
            Text(byteSize(size) + " · " + why)
                .captionFont()
                .foregroundStyle(Palette.muted)
            Button(looks ? "用快速查看打开" : "用其他应用打开", systemImage: looks ? "eye" : "square.and.arrow.up") {
                copy { url in if looks { quickLook = url } else { sharing = url } }
            }
            .buttonStyle(PillStyle(kind: .primary))
            .disabled(model.workspace.transferring)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 72)
    }

    /// At the bottom, over the file: how far a download got, with 取消; then for a moment how the save or share went.
    @ViewBuilder
    private func status() -> some View {
        let workspace = model.workspace
        if workspace.transferring || note != nil {
            HStack(spacing: 12) {
                if workspace.transferring {
                    ProgressView()
                    Text(L(workspace.transfer.isEmpty ? "正在准备…" : workspace.transfer))
                        .noteFont()
                        .monospacedDigit()
                        .foregroundStyle(Palette.ink)
                    Button("取消") { workspace.cancelCopy() }
                        .buttonStyle(PillStyle(kind: .text))
                } else if let note {
                    Text(L(note))
                        .noteFont()
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    if saved != nil && note.hasPrefix("已保存到所选位置") {
                        Button("打开") { openSaved() }
                            .buttonStyle(PillStyle(kind: .text))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .task(id: note) {
                guard let shown = note else { return }
                AccessibilityNotification.Announcement(shown).post()
                try? await Task.sleep(for: .seconds(6))
                if note == shown { note = nil }
            }
        }
    }

    /// What Quick Look shows on a phone: Office and iWork documents, PDFs, pictures, text, sound and video.
    static func quickLooks(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return ["doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "csv", "txt", "md", "pdf",
                "png", "jpg", "jpeg", "heic", "gif", "webp", "tif", "tiff", "mp3", "m4a", "wav", "mp4", "mov", "m4v", "usdz"]
            .contains(String(name[name.index(after: dot)...]))
    }

    /// A copy of the file to hand to the system; one at a time, its download shown at the bottom.
    private func copy(_ then: @escaping (URL) -> Void) {
        guard !model.workspace.transferring else { return }
        note = nil
        Task {
            do {
                then(try await model.workspace.fileCopy())
            } catch is CancellationError {
                note = "已取消下载"
            } catch {
                note = describe(error)
            }
        }
    }

    /// The copy where 保存到文件 put it, in Quick Look, while the system lets this app read it there.
    private func openSaved() {
        guard let saved else { return }
        if saved.startAccessingSecurityScopedResource() { reading = saved }
        quickLook = saved
    }
}

/// The system share sheet; [done] says whether the user finished it (not just closed it).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let done: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 本轮差异 (spec 4.5, B12; Android DiffPage): what the source's record says the turn changed, unified, with line
/// numbers and + / − so it does not rest on red and green. Long lines scroll sideways inside their block; ⋯ wraps
/// them instead.
struct DiffPage: View {
    let model: AppModel
    @State private var wrap = false

    var body: some View {
        let workspace = model.workspace
        let data = workspace.data
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !data["path"].string().isEmpty {
                    Text(data["path"].string())
                        .captionFont()
                        .foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                }
                if workspace.paneBusy { ProgressView().frame(maxWidth: .infinity) }
                if let error = workspace.paneError {
                    Text(L(error))
                        .noteFont()
                        .foregroundStyle(Palette.danger)
                }
                Text("来源记录提供的本轮差异；不根据当前文件猜测旧版本。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                ForEach(Array(data["hunks"].array.enumerated()), id: \.offset) { _, hunk in
                    DiffHunk(text: hunk.string(), wrap: wrap)
                }
                if data.has("next") {
                    Button("下一页差异") { workspace.diff(data["ref"].string(), offset: Int(data["next"].int64())) }
                        .buttonStyle(PillStyle())
                        .disabled(workspace.paneBusy)
                }
            }
            // A wide column does not stretch the diff's lines the whole way across.
            .frame(maxWidth: 1000, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.page)
        .navigationTitle("本轮差异")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("自动换行", isOn: $wrap)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel(Text("差异显示"))
            }
        }
    }
}

/// One hunk: the old and new line numbers, the sign, the line. Each line's colour runs the block's whole width.
private struct DiffHunk: View {
    let text: String
    let wrap: Bool
    @State private var width: CGFloat = 0

    struct Line: Identifiable {
        let id: Int
        let old: String
        let new: String
        let sign: String
        let text: String
    }

    var body: some View {
        let lines = Self.lines(text)
        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: 0) {
                    Text(line.old).frame(width: 34, alignment: .trailing)
                    Text(line.new).frame(width: 34, alignment: .trailing)
                    Text(line.sign == "@" ? "" : line.sign).frame(width: 18)
                    Text(line.text.isEmpty ? " " : line.text)
                        .fixedSize(horizontal: !wrap, vertical: true)
                        .padding(.trailing, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .codeFont()
                .foregroundStyle(line.sign == "@" ? Palette.muted : line.sign == "+" ? Palette.success : line.sign == "−" ? Palette.danger : Palette.ink)
                .padding(.vertical, 1)
                .background(line.sign == "+" ? Palette.success.opacity(0.12) : line.sign == "−" ? Palette.danger.opacity(0.10) : .clear)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(Self.spoken(line)))
            }
        }
        .padding(.vertical, 8)
        .frame(minWidth: width, alignment: .leading)
        Group {
            if wrap {
                rows
            } else {
                ScrollView(.horizontal, showsIndicators: false) { rows }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Palette.codeFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Palette.codeEdge, lineWidth: 1))
        .textSelection(.enabled)
    }

    static func spoken(_ line: Line) -> String {
        switch line.sign {
        case "+": return LF("新增第%@行：%@", line.new, line.text)
        case "−": return LF("删除原第%@行：%@", line.old, line.text)
        case "@": return line.text
        default: return LF("第%@行：%@", line.new, line.text)
        }
    }

    /// Lines with their numbers, counted from each @@ -a,b +c,d @@ header.
    static func lines(_ hunk: String) -> [Line] {
        var old = 0
        var new = 0
        var result: [Line] = []
        for (index, raw) in hunk.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw)
            if line.hasPrefix("@@") {
                let numbers = line.split(separator: " ").dropFirst().prefix(2).map { part in
                    Int(part.dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                old = numbers.first ?? 0
                new = numbers.count > 1 ? numbers[1] : 0
                result.append(Line(id: index, old: "", new: "", sign: "@", text: line))
            } else if line.hasPrefix("+") {
                result.append(Line(id: index, old: "", new: String(new), sign: "+", text: String(line.dropFirst())))
                new += 1
            } else if line.hasPrefix("-") {
                result.append(Line(id: index, old: String(old), new: "", sign: "−", text: String(line.dropFirst())))
                old += 1
            } else {
                result.append(Line(id: index, old: String(old), new: String(new), sign: "", text: line.hasPrefix(" ") ? String(line.dropFirst()) : line))
                old += 1
                new += 1
            }
        }
        return result
    }
}

private struct FileChunkBar: View {
    let state: TextChunkBarState
    let loadMore: () -> Void
    let reload: () -> Void

    var body: some View {
        if state != .hidden {
            HStack {
                switch state {
                case .hidden:
                    EmptyView()
                case let .more(loadedMB, totalMB):
                    Text(LF("已加载 %@ MB，共 %@ MB", loadedMB, totalMB))
                    Spacer()
                    Button("加载下一段", action: loadMore)
                case .loading:
                    ProgressView()
                    Text("正在加载下一段…")
                    Spacer()
                    Button("加载下一段") {}.disabled(true)
                case .complete:
                    Text("已加载全部内容")
                case .capReached:
                    Text("已加载 10 MB，后面的内容请保存文件后查看")
                case .invalidOffset:
                    Text("这个位置读不了，请从头重新打开文件").foregroundStyle(Palette.danger)
                    Spacer()
                    Button("从头打开", action: reload)
                case let .error(message):
                    Text(L(message)).foregroundStyle(Palette.danger)
                    Spacer()
                    Button("再试一次", action: loadMore)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .noteFont()
            .foregroundStyle(Palette.muted)
            .buttonStyle(PillStyle())
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Palette.panel)
            .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
        }
    }
}
