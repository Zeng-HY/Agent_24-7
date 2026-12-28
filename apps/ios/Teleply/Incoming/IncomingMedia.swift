import SwiftUI
import Observation
import TeleplyModel
import TeleplyState
#if DEBUG
import AVFoundation
#endif

/// Only the user can choose the destination. No selected computer or account is
/// passed to the share extension. The app checks the target again before import.
@MainActor @Observable
final class IncomingMedia {
    var first: MediaInbox.Batch?
    var issue: String?
    private(set) var busy = false

    #if DEBUG
    private var preview: MediaInbox?
    var isDemo: Bool { preview != nil }
    /// The sample account gets its own throwaway container. It must never read
    /// a real recording from the app group or ask for microphone permission.
    func prepareFixture() throws {
        guard LaunchOptions.usesDemo, ProcessInfo.processInfo.arguments.contains("-TeleplyTestInbox"),
              preview == nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = try MediaInbox(container: folder)
        let url = folder.appendingPathComponent("会议录音.wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000) else { return }
        buffer.frameLength = 16000
        buffer.floatChannelData?[0].update(repeating: 0, count: 16000)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let batch = try local.begin(count: 1)
        try local.copy(url, name: url.lastPathComponent, to: batch, index: 0)
        try local.finish(batch, count: 1)
        try FileManager.default.removeItem(at: url)
        preview = local
    }
    #else
    var isDemo: Bool { false }
    #endif

    private func store() throws -> MediaInbox {
        #if DEBUG
        if let preview { return preview }
        #endif
        return try MediaInbox.open()
    }

    func scan() {
        guard !busy else { return }
        do { first = try store().next() }
        catch { first = nil }
    }

    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let fm = FileManager.default
                    let inbox = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                        .appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath()
                    let systemCopy = url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path
                    guard scoped || systemCopy else { throw MediaInbox.Failure.invalid }
                    let store = try MediaInbox.open()
                    let folder = try store.begin(count: 1)
                    var error: NSError?
                    var result: Result<Void, Error>?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { readable in
                        result = Result { try store.copy(readable, name: url.lastPathComponent, to: folder, index: 0) }
                    }
                    do {
                        if let error { throw error }
                        guard let result else { throw MediaInbox.Failure.invalid }
                        try result.get()
                        try store.finish(folder, count: 1)
                    } catch {
                        store.discard(folder)
                        throw error
                    }
                }.value
                scan()
            } catch MediaInbox.Failure.tooLarge {
                issue = L("单个文件不能超过 64 MB")
            } catch {
                issue = L("无法读取附件，请从文件重新选择。")
            }
        }
    }

    func attach(_ batch: MediaInbox.Batch, to owner: ChatKey, model: AppModel) {
        guard !busy, first == batch, model.workspace.ready, isDemo == model.fixture, !model.expired,
              owner == model.workspace.key, owner.device == model.device?.id, owner.scope == model.scope else { return }
        busy = true
        Task {
            defer { busy = false; scan() }
            do {
                try await model.importLocalAttachments(batch.files, for: owner)
                try store().discard(batch.folder)
                first = nil
            } catch { issue = describe(error) }
        }
    }

    func discard(_ batch: MediaInbox.Batch) {
        guard first == batch, !busy else { return }
        try? store().discard(batch.folder)
        first = nil
        scan()
    }
}

struct IncomingStrip: View {
    let model: AppModel
    let newChat: Bool
    @Environment(IncomingMedia.self) private var inbox
    @State private var removing = false

    private var destination: ChatKey? {
        guard model.workspace.ready, !model.workspace.busy, !model.busy,
              !model.expired, model.fixture == inbox.isDemo, let key = model.workspace.key, key.app == model.app,
              key.device == model.device?.id, key.scope == model.scope else { return nil }
        guard model.canAttachFiles(to: key), !model.workspace.importingAttachments else { return nil }
        if newChat { return key.chat == "@new" && model.workspace.pane == "new" ? key : nil }
        return model.screen == .reading && model.workspace.pane == nil && model.conversation.key == key &&
            model.chat?.id == key.chat ? key : nil
    }

    var body: some View {
        if model.fixture == inbox.isDemo, !model.expired, let batch = inbox.first {
            HStack(spacing: 10) {
                Image(systemName: "paperclip")
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: batch.files.first?.lastPathComponent ?? "")
                        .font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if batch.files.count > 1 { Text(verbatim: "+\(batch.files.count - 1)").font(.caption) }
                    if !newChat && model.screen != .reading {
                        Text("选择对话或新建").font(.caption).foregroundStyle(.secondary)
                    } else {
                        let title = newChat ? L("新建对话") : (model.chat?.title ?? L("对话"))
                        Text(verbatim: [model.device?.label, model.catalog.name(model.app), title]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if inbox.busy { ProgressView() }
                else if newChat || model.screen == .reading {
                    let owner = destination
                    Button("添加到草稿") {
                        if let owner, destination == owner { inbox.attach(batch, to: owner, model: model) }
                    }
                    .disabled(owner == nil)
                    .buttonStyle(.borderedProminent).tint(Gilt.gold).foregroundStyle(.black)
                    .accessibilityIdentifier("incoming.attach")
                }
                Button { removing = true } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(Text("移除")).disabled(inbox.busy)
            }
            .padding(.leading, 15).padding(.trailing, 3).padding(.vertical, 5)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 14).padding(.top, newChat ? 14 : 4)
            .accessibilityElement(children: .contain).accessibilityIdentifier("incoming.files")
            .confirmationDialog("移除待添加的附件？", isPresented: $removing) {
                Button("移除", role: .destructive) { inbox.discard(batch) }
                Button("取消", role: .cancel) {}
            }
        }
        if let text = inbox.issue {
            Button { inbox.issue = nil } label: {
                Label(text, systemImage: "exclamationmark.triangle").font(.footnote)
                    .padding(.horizontal, 16).frame(minHeight: 44)
            }
        }
    }
}
