import SwiftUI
import TeleplyModel
import TeleplyState

struct SideChatSheet: View {
    let model: AppModel
    let initialQuote: String
    @Environment(\.dismiss) private var dismiss
    @State private var voice = VoiceInput()
    @State private var draft: SideChatDraftState
    @State private var hasQuote: Bool
    @State private var submitting = false
    @State private var failure = ""

    init(model: AppModel, initialQuote: String) {
        self.model = model
        self.initialQuote = initialQuote
        _draft = State(initialValue: SideChatDraftState(app: model.defaultSideChatApp, quote: sideChatQuote(initialQuote)))
        _hasQuote = State(initialValue: !initialQuote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("用哪个助手") {
                    Picker("用哪个助手", selection: $draft.app) {
                        ForEach(model.sideChatApps, id: \.self) { app in
                            Text(Labels.sourceName(app, catalog: model.catalog)).tag(app)
                        }
                    }
                    .disabled(submitting || draft.locked)
                }
                if hasQuote {
                    Section("引用的内容") {
                        TextField("引用的内容", text: $draft.quote, axis: .vertical)
                            .lineLimit(3...8)
                        Button("清除引用") {
                            draft.quote = ""
                            hasQuote = false
                        }
                    }
                    .disabled(submitting || draft.locked)
                }
                Section {
                    TextField(L("输入想另问的问题"), text: $draft.text, axis: .vertical)
                        .lineLimit(3...8)
                        .disabled(submitting || draft.locked || voice.active)
                    if !draft.locked, let key = model.conversation.key {
                        DraftVoiceControls(model: model, voice: voice, text: $draft.text,
                                           title: model.chat?.title ?? "", folder: model.chat?.folder ?? "") {
                            guard !submitting, !draft.locked, model.conversation.key == key,
                                  model.chat?.id == key.chat else { return nil }
                            return key
                        }
                        .id(key)
                        .disabled(submitting)
                    }
                    if !failure.isEmpty { Text(L(failure)).foregroundStyle(Palette.danger) }
                    Button(submitting ? L("正在创建侧边对话…") : (draft.locked ? L("再试一次") : L("开始提问"))) {
                        submit()
                    }
                    .disabled(submitting || voice.active || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(.borderless)
                }
            }
            .navigationTitle("开侧边对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }.disabled(submitting)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
    }

    private func submit() {
        guard !submitting, !voice.active else { return }
        let question = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let requestID = draft.prepareRequestID()
        submitting = true
        failure = ""
        Task {
            do {
                try await model.createSideChat(app: draft.app, text: question, quote: draft.quote, requestID: requestID)
                dismiss()
            } catch {
                let classified = (error as? SideChatFailure) ?? SideChatFailure.classify(error)
                switch classified.kind {
                case .inProgress, .noReply: draft.noteUncertain()
                case .badRequest: draft.noteBadRequest()
                case .unsupported: draft.noteUnsupported()
                }
                failure = classified.message
                submitting = false
            }
        }
    }
}
