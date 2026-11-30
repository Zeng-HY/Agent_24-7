import SwiftUI
import TeleplyModel
import TeleplyState

private struct TermEditorRequest: Identifiable {
    let id = UUID()
    let entry: VoiceTerm
    var old: String?
}

struct VoiceTermsView: View {
    let model: AppModel
    @State private var editor: TermEditorRequest?
    @State private var removing: String?
    @State private var busy = false
    @State private var failed = false
    @State private var status = ""

    private var online: Bool { model.device?.connectable == true }

    private var writable: Bool { online && !busy && !failed }

    var body: some View {
        List {
            if let dictionary = model.voiceDictionary {
                if dictionary.structured {
                    Section {
                        Button("添加词") { editor = TermEditorRequest(entry: VoiceTerm(word: "")) }
                            .buttonStyle(PillStyle(kind: .primary, wide: true))
                            .disabled(!writable)
                        if dictionary.entries.isEmpty {
                            Text("加上你常说的人名、公司名、术语，转写会更准。不用加同音错字。")
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    if !dictionary.suggestions.isEmpty { suggestions(dictionary) }
                    ForEach(dictionary.categories + [""], id: \.self) { category in
                        categorySection(category, dictionary: dictionary)
                    }
                } else {
                    Text("电脑端更新后可以用表单添加").foregroundStyle(Palette.muted)
                }
            }
            if !online { Text("电脑未连接，连上后可以保存词典。").foregroundStyle(Palette.muted) }
            if !status.isEmpty {
                Text(status).noteFont().task(id: status) { AccessibilityNotification.Announcement(status).post() }
            }
            if failed {
                Button("重试") { Task { await load() } }.disabled(!online || busy)
            }
            if let dictionary = model.voiceDictionary {
                NavigationLink("编辑原文") {
                    RawVoiceTermsView(model: model, original: dictionary.text) { status = L("已保存") }
                }
                .disabled(failed || busy)
            } else if !failed && online {
                ProgressView()
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("语音词典")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: online) { if online { await load() } }
        .sheet(item: $editor) { request in
            if let dictionary = model.voiceDictionary {
                VoiceTermForm(model: model, dictionary: dictionary, request: request) { status = L($0) }
            }
        }
        .alert("删除这个词？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { word in
            Button("删除", role: .destructive) { change("voice/terms/remove", ["word": .string(word)], success: "已删除") }
            Button("取消", role: .cancel) {}
        } message: { word in Text(word) }
    }

    @ViewBuilder
    private func categorySection(_ category: String, dictionary: VoiceDictionary) -> some View {
        let terms = dictionary.entries.filter { $0.category == category }
            .sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
        if !terms.isEmpty {
            Section {
                ForEach(terms, id: \.word) { entry in
                    Button { editor = TermEditorRequest(entry: entry, old: entry.word) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.word).foregroundStyle(Palette.ink)
                            if !entry.note.isEmpty { Text(entry.note).captionFont().foregroundStyle(Palette.muted) }
                            if !entry.wrong.isEmpty {
                                Text(LF("常错：%@", entry.wrong.joined(separator: "、")))
                                    .captionFont().foregroundStyle(Palette.muted)
                            }
                        }
                    }
                    .disabled(busy || failed)
                    .swipeActions {
                        Button("删除", role: .destructive) { removing = entry.word }.disabled(!writable)
                    }
                }
            } header: { Text(L(category.isEmpty ? "未分类" : category)) }
        }
    }

    private func suggestions(_ dictionary: VoiceDictionary) -> some View {
        Section("建议添加") {
            ForEach(dictionary.suggestions, id: \.word) { suggestion in
                let heard = dictionary.learned.first { $0.typed == suggestion.word }?.heard
                HStack {
                    VStack(alignment: .leading) {
                        Text(suggestion.word)
                        Text(LF("你改过 %lld 次", Int64(suggestion.count))).captionFont().foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    Button("添加") { editor = TermEditorRequest(entry: VoiceTerm(word: suggestion.word)) }
                    Button("忽略") {
                        guard let heard else { return }
                        change("voice/terms/learn", ["heard": .string(heard), "typed": .string(suggestion.word),
                                                     "dismiss": true], success: "已忽略")
                    }
                    .disabled(heard == nil)
                }
                .buttonStyle(.borderless)
                .disabled(!writable)
            }
        }
    }

    private func load() async {
        do {
            try await model.loadVoiceDictionary()
            if failed { status = "" }
            failed = false
        } catch is CancellationError {
        } catch {
            status = LF("没读到词典：%@", describe(error))
            failed = true
        }
    }

    private func change(_ route: String, _ body: JSONValue, success: String) {
        guard writable else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.loadVoiceDictionary(route, body: body)
                status = L(success)
            } catch { status = L(describe(error)) }
        }
    }
}

private struct VoiceTermForm: View {
    let model: AppModel
    let dictionary: VoiceDictionary
    let request: TermEditorRequest
    let saved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var term: VoiceTerm
    @State private var alias = ""
    @State private var advanced = false
    @State private var confirming = false
    @State private var busy = false
    @State private var error = ""

    init(model: AppModel, dictionary: VoiceDictionary, request: TermEditorRequest, saved: @escaping (String) -> Void) {
        self.model = model
        self.dictionary = dictionary
        self.request = request
        self.saved = saved
        _term = State(initialValue: request.entry)
        _advanced = State(initialValue: !request.entry.reading.isEmpty)
    }

    private var candidate: VoiceTerm {
        var value = term
        value.word = value.word.trimmingCharacters(in: .whitespaces)
        let pending = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty && !value.wrong.contains(pending) { value.wrong.append(pending) }
        return value
    }
    private var validation: String? {
        candidate.validation(existing: dictionary.entries, old: request.old, categories: dictionary.categories)
    }
    private var online: Bool { model.device?.connectable == true }

    var body: some View {
        NavigationStack {
            Form {
                Section("写法") {
                    TextField("正确写法", text: $term.word)
                    Picker("类别", selection: $term.category) {
                        Text("未分类").tag("")
                        ForEach(dictionary.categories, id: \.self) { Text(L($0)).tag($0) }
                    }.pickerStyle(.menu)
                }
                Section("补充说明") { TextField("比如：同事、合作方、翻译公司", text: $term.note) }
                Section {
                    if !term.wrong.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(Array(term.wrong.enumerated()), id: \.offset) { item in
                                    Button {
                                        if let index = term.wrong.firstIndex(of: item.element) { term.wrong.remove(at: index) }
                                    } label: {
                                        HStack {
                                            Text(item.element)
                                            Image(systemName: "xmark.circle.fill")
                                        }
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(Palette.controlFill, in: Capsule())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(Text(LF("移除 %@", item.element)))
                                }
                            }
                        }
                    }
                    TextField("输入常错写法后按回车", text: $alias)
                        .submitLabel(.done)
                        .onSubmit {
                            guard candidate.wrong.count <= 10, alias.trimmingCharacters(in: .whitespaces).count <= 30 else { return }
                            term.wrong = candidate.wrong
                            alias = ""
                        }
                } header: { Text("常错写法") } footer: {
                    Text("只填读音差得远、老是错的写法；同音字不用填")
                }
                DisclosureGroup("高级", isExpanded: $advanced) {
                    LabeledContent("读音（多音字）") {
                        TextField("比如 chong qing", text: $term.reading)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                }
                Section {
                    if let validation { Text(L(validation)).noteFont().foregroundStyle(Palette.muted) }
                    if !online { Text("电脑未连接，连上后可以保存词典。").noteFont() }
                    if !error.isEmpty { Text(error).noteFont() }
                    Button("保存") { submit(removing: false) }
                        .buttonStyle(PillStyle(kind: .primary, wide: true))
                        .disabled(validation != nil || !online)
                    if request.old != nil {
                        Button("删除", role: .destructive) { confirming = true }.disabled(!online)
                    }
                }
            }
            .disabled(busy)
            .scrollContentBackground(.hidden)
            .background(Palette.page)
            .navigationTitle(L(request.old == nil ? "添加词" : "编辑词条"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .alert("删除这个词？", isPresented: $confirming) {
                Button("删除", role: .destructive) { submit(removing: true) }
                Button("取消", role: .cancel) {}
            } message: { Text(request.old ?? "") }
        }
    }

    private func submit(removing: Bool) {
        guard !busy, online, removing || validation == nil else { return }
        let old = request.old ?? ""
        var fields = candidate.json.object
        fields["old"] = .string(old)
        let body: JSONValue = removing ? ["word": .string(old)] : .object(fields)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.loadVoiceDictionary(removing ? "voice/terms/remove" : "voice/terms/entry", body: body)
                saved(removing ? "已删除" : "已保存")
                dismiss()
            } catch { self.error = L(describe(error)) }
        }
    }
}

private struct RawVoiceTermsView: View {
    let model: AppModel
    let saved: () -> Void
    @State private var text: String
    @State private var busy = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, original: String, saved: @escaping () -> Void) {
        self.model = model
        self.saved = saved
        _text = State(initialValue: original)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $text)
                .bodyFont()
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 240)
                .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.line, lineWidth: 1))
                .disabled(busy)
                .accessibilityLabel(Text("语音词典，每行一个词"))
            Text("每行一个词，存在电脑上。").noteFont().foregroundStyle(Palette.muted)
            if model.device?.connectable != true { Text("电脑未连接，连上后可以保存词典。").noteFont() }
            if !error.isEmpty { Text(error).noteFont() }
            Button("保存") {
                guard !busy, model.device?.connectable == true else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await model.loadVoiceDictionary(body: ["text": .string(text)])
                        saved()
                        dismiss()
                    } catch { self.error = L(describe(error)) }
                }
            }
            .buttonStyle(PillStyle(kind: .primary, wide: true))
            .disabled(model.device?.connectable != true || busy)
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Palette.page)
        .navigationTitle("编辑原文")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
    }
}
