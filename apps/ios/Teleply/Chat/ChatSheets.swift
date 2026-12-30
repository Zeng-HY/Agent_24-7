import SwiftUI
import TeleplyModel
import TeleplyState

/// 查找消息 (web reading-ui.js; Android SearchSheet): a keyword, 查找, and the matches; a match opens the
/// conversation around it. A full, opaque sheet: it is read closely (spec 2.5).
struct SearchSheet: View {
    let model: AppModel
    /// Called with the message that is gone to: the page under everything shows it.
    let found: () -> Void
    @State private var query: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, found: @escaping () -> Void = {}) {
        self.model = model
        self.found = found
        _query = State(initialValue: model.searchQuery)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("", text: $query, prompt: Text("消息关键词").foregroundStyle(Palette.muted))
                        .bodyFont()
                        .foregroundStyle(Palette.ink)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit(search)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(focused ? Palette.accent : Palette.line, lineWidth: 1))
                        .accessibilityLabel(Text("消息关键词"))
                    Button("查找", action: search)
                        .buttonStyle(PillStyle(kind: .primary))
                        .frame(maxWidth: .infinity)
                        .disabled(model.busy || query.trimmingCharacters(in: .whitespaces).isEmpty)
                    if model.searched {
                        if model.hits.isEmpty {
                            Text("没有找到匹配的消息")
                                .noteFont()
                                .foregroundStyle(Palette.muted)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(model.hits.enumerated()), id: \.element.id) { index, hit in
                                    if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 16) }
                                    Button {
                                        dismiss()
                                        found()
                                        model.jump(to: hit)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(hit.text)
                                                .bodyFont()
                                                .foregroundStyle(Palette.ink)
                                                .lineLimit(3)
                                                .multilineTextAlignment(.leading)
                                            Text(L(hit.role == "user" ? "你" : Labels.sourceName(model.app, catalog: model.catalog)))
                                                .captionFont()
                                                .foregroundStyle(Palette.muted)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                    }
                                    .buttonStyle(RowPressStyle(radius: 0, pressed: Palette.groupPressed))
                                }
                            }
                            .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        if model.hitMore {
                            Button("更多结果") { model.searchHistory(model.searchQuery, more: true) }
                                .buttonStyle(PillStyle(kind: .text))
                                .disabled(model.busy)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("查找消息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationBackground(Palette.sheet)
        .onAppear { focused = query.isEmpty }
    }

    private func search() {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, !model.busy else { return }
        model.searchHistory(words)
    }
}

/// 选择文字 (web #readerSheet; spec 4.3): the original text at 17 pt, line height 1.75, in the system's own text
/// view, so the selection handles, 查询, 翻译 and 共享 all work; 复制全部 below.
struct SelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                SelectableText(text: text)
                Button("复制全部") {
                    UIPasteboard.general.string = text
                    dismiss()
                }
                .buttonStyle(PillStyle(kind: .primary))
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .navigationTitle("选择文字")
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

/// 待核对发送记录 (web workspace-ui.js; Android PendingSheet): sends whose result is not confirmed yet. 核对状态
/// reads the receipt again; 恢复提交快照 puts a send back in an empty box. 11-26 (handoff §3.1 point 6): a copy the
/// computer has no record of can be sent again under its own request id, and a send whose result is unknown can be
/// put back in the box (as a new request) or taken off the list. Nothing is sent again by itself.
struct PendingSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// 待确认's 移除 asks first (handoff 11-26 §3.1 point 4).
    @State private var removing: Submission?

    var body: some View {
        let chat = model.conversation
        let rows = chat.submissions.filter {
            ["提交中", unknownReceiptLabel, missingLabel, "已接收", "已排队"].contains($0.label)
        }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("核对电脑是否收到消息，不会重发。")
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                    if rows.isEmpty {
                        Text("没有待核对的记录")
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                    }
                    ForEach(rows) { record in
                        let missing = record.label == missingLabel
                        let unsure = record.action == "send" && !missing && chat.mayBeMissing(record)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Hints.text(L(record.label)))
                                .buttonFont()
                                .foregroundStyle(missing || labelled(record, unknownReceiptLabel) ? Palette.warning : Palette.ink)
                            Text(record.text)
                                .scaledFont(15, relativeTo: .callout, lineHeight: 1.6)
                                .foregroundStyle(Palette.ink)
                                .lineLimit(4)
                            if missing {
                                Text("电脑没收到这条消息，可以重发。")
                                    .noteFont()
                                    .foregroundStyle(Palette.muted)
                            } else if unsure {
                                Text("电脑查不到这条的记录，可能没收到。")
                                    .noteFont()
                                    .foregroundStyle(Palette.muted)
                            }
                            if chat.checking.contains(record.request) {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在核对…")
                                        .noteFont()
                                        .foregroundStyle(Palette.muted)
                                }
                                .accessibilityElement(children: .combine)
                            } else if let note = chat.checkNotes[record.request] {
                                Text(checkResultSentence(note))
                                    .noteFont()
                                    .foregroundStyle(Palette.muted)
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) { actions(chat: chat, record: record, missing: missing, unsure: unsure) }
                                VStack(alignment: .leading, spacing: 8) { actions(chat: chat, record: record, missing: missing, unsure: unsure) }
                            }
                            // 11-26: the button stays visible when the box already has words; this says why it
                            // cannot be used.
                            if !chat.draft.isEmpty, missing || unsure {
                                Text("输入框里有字，先清空才能恢复")
                                    .noteFont()
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Palette.line, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle("待核对发送记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("\(rows.count) 条")
                        .captionFont()
                        .foregroundStyle(Palette.muted)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationBackground(Palette.sheet)
        .alert("只从手机上去掉这条？", isPresented: removingShown, presenting: removing) { record in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { chat.dismiss(record) }
        } message: { _ in
            Text("只从手机上去掉这条。如果电脑其实收到了，它仍会出现在对话里。")
        }
    }

    private var removingShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    @ViewBuilder
    private func actions(chat: ChatModel, record: Submission, missing: Bool, unsure: Bool) -> some View {
        Button("核对状态") { chat.check(record) }
            .buttonStyle(PillStyle())
            .disabled(chat.submitting)
        if record.action == "send", missing {
            Button("重发") { chat.resend(record) }
                .buttonStyle(PillStyle(kind: .text))
                .disabled(chat.submitting || !(chat.control.available || sendsWhileAway(record.app)))
        }
        if record.action == "send" {
            if missing || unsure {
                // Its words go back in the box and this copy leaves the list, so sending them is a new request; the
                // old request id is never posted again from here.
                Button("恢复草稿") { chat.restoreAndRemove(record) }
                    .buttonStyle(PillStyle(kind: .text))
                    .disabled(!chat.draft.isEmpty || chat.submitting)
            } else {
                Button("恢复提交快照") { chat.restore(record) }
                    .buttonStyle(PillStyle(kind: .text))
                    .disabled(!chat.draft.isEmpty || chat.submitting)
            }
        }
        if missing || labelled(record, unknownReceiptLabel) {
            Button("移除") {
                if missing { chat.dismiss(record) } else { removing = record }
            }
            .buttonStyle(PillStyle(kind: .text))
        }
    }
}

/// One saved prompt (web prompt library).
private struct Prompt: Codable, Equatable {
    var name: String
    var text: String
}

/// 常用提示语 (web prompt library; Android PromptLibrarySheet): insert into the draft; add, edit and delete. Kept on
/// this phone only.
struct PromptLibrarySheet: View {
    let model: AppModel
    /// Called once the words stand in the box on the page under everything.
    var used: () -> Void = {}
    @State private var items: [Prompt] = PromptLibrarySheet.load()
    @State private var editing: Int?
    @State private var name = ""
    @State private var text = ""
    @State private var removing: Int?
    @Environment(\.dismiss) private var dismiss

    private static let key = "teleply.prompts"

    private static func load() -> [Prompt] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Prompt].self, from: data)) ?? []
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let editing {
                        editor(editing)
                    } else {
                        if items.isEmpty {
                            Text("添加后，写消息时可直接插入提示语。")
                                .noteFont()
                                .foregroundStyle(Palette.muted)
                        }
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.name)
                                    .scaledFont(14, .semibold, relativeTo: .subheadline)
                                    .foregroundStyle(Palette.ink)
                                Text(item.text)
                                    .smallBodyFont()
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(3)
                                HStack(spacing: 8) {
                                    Button("插入") {
                                        let current = model.conversation.draft
                                        let trimmed = current.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                                        model.conversation.replaceDraft(current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.text : trimmed + "\n" + item.text)
                                        dismiss()
                                        used()
                                    }
                                    .buttonStyle(PillStyle(kind: .primary))
                                    Button("编辑") {
                                        name = item.name
                                        text = item.text
                                        self.editing = index
                                    }
                                    .buttonStyle(PillStyle())
                                    Button("删除") { removing = index }
                                        .buttonStyle(PillStyle(kind: .text))
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Palette.line, lineWidth: 1))
                        }
                        Button {
                            name = ""
                            text = ""
                            editing = -1
                        } label: {
                            Label("添加提示语", systemImage: "plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillStyle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle("常用提示语")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationBackground(Palette.sheet)
        .alert("删除这条提示语？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { index in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                if items.indices.contains(index) { items.remove(at: index) }
                save()
            }
        } message: { index in
            Text("「\(items.indices.contains(index) ? items[index].name : "")」会从这台手机上删除。")
        }
    }

    @ViewBuilder
    private func editor(_ index: Int) -> some View {
        TextField("", text: $name, prompt: Text("名称").foregroundStyle(Palette.muted))
            .bodyFont()
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.line, lineWidth: 1))
            .accessibilityLabel(Text("名称"))
        TextField("", text: $text, prompt: Text("内容").foregroundStyle(Palette.muted), axis: .vertical)
            .bodyFont()
            .lineLimit(3...8)
            .padding(14)
            .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.line, lineWidth: 1))
            .accessibilityLabel(Text("内容"))
        HStack(spacing: 8) {
            Button("保存") {
                let item = Prompt(name: name.trimmingCharacters(in: .whitespaces), text: text)
                if index >= 0, items.indices.contains(index) { items[index] = item } else { items.append(item) }
                save()
                editing = nil
            }
            .buttonStyle(PillStyle(kind: .primary))
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消") { editing = nil }
                .buttonStyle(PillStyle())
        }
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.alwaysBounceVertical = true
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = max(0, font.pointSize * 1.75 - font.lineHeight)
        view.attributedText = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: UIColor(named: "Ink") ?? .label,
            .paragraphStyle: paragraph,
        ])
    }
}

struct ForkQuestionSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var voice = VoiceInput()
    @State private var requestID = UUID()
    @State private var prompt = ""
    @State private var submitting = false
    @State private var failure = ""

    var body: some View {
        Form {
            Section(L("从这里另开对话")) {
                TextField(L("首条消息（可选）"), text: $prompt, axis: .vertical)
                    .disabled(voice.active)
                if let key = model.conversation.key {
                    DraftVoiceControls(model: model, voice: voice, text: $prompt,
                                       title: model.chat?.title ?? "", folder: model.chat?.folder ?? "") {
                        guard !submitting, model.conversation.key == key, model.chat?.id == key.chat else { return nil }
                        return key
                    }
                    .id(key)
                }
                if !failure.isEmpty { Text(L(failure)).foregroundStyle(Palette.danger) }
                Button(L("创建对话")) {
                    guard !submitting, !voice.active else { return }
                    submitting = true
                    Task {
                        do {
                            try await model.forkChat(prompt: prompt, requestID: requestID)
                            dismiss()
                        } catch {
                            failure = describe(error)
                            submitting = false
                        }
                    }
                }
                .disabled(voice.active)
                .buttonStyle(.borderless)
            }
        }
        .disabled(submitting)
        .interactiveDismissDisabled(submitting)
    }
}
