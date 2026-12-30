import SwiftUI
import Observation
import TeleplyModel
import TeleplyState
#if DEBUG
import AVFoundation
#endif

/// Files that wait for a conversation: opened with 遥应, or left for it on its page in the system's share sheet (存到遥应). Only the person
/// chooses where they go, and that is looked at again before they do.
@MainActor @Observable
final class IncomingMedia {
    var first: MediaInbox.Batch?
    var issue: String?
    private(set) var busy = false
    /// The page in the share sheet was still sending: something may have come of it.
    @ObservationIgnored var news: () -> Void = {}
    @ObservationIgnored private var waiting: Task<Void, Never>?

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
        let batch = try local.begin()
        try local.copy(url, to: batch, at: 0)
        try local.finish(batch)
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
        waiting?.cancel()
        guard !busy else { return }
        let store = try? store()
        first = store?.next(except: isDemo ? [] : MediaGroup.folder.map { ShareFolder(container: $0).posted } ?? [])
        // The page behind works on for a while. What it cannot finish waits here afterwards.
        guard let store, store.sending else { return }
        waiting = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.news()
            self?.scan()
        }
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
                    guard scoped || systemCopy else { throw MediaInbox.Failure.unreadable }
                    let store = try MediaInbox.open()
                    let batch = try store.begin()
                    do {
                        var refused: NSError?
                        var result: Result<URL, any Error>?
                        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &refused) { readable in
                            result = Result { try store.copy(readable, name: url.lastPathComponent, to: batch, at: 0) }
                        }
                        guard let result else { throw refused ?? MediaInbox.Failure.unreadable }
                        _ = try result.get()
                        try store.finish(batch)
                    } catch {
                        store.discard(batch)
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
              owner == model.workspace.key, owner.device == model.device?.id, owner.scope == model.scope, let store = try? store() else { return }
        busy = true
        issue = nil
        // At once: when the files are copied another conversation may be open.
        write(batch.words, to: owner, model)
        try? store.finish(batch.id)
        let files = model.fitting(batch.files, for: owner)
        Task {
            defer { busy = false; scan() }
            do {
                // Without room for any of them it says why.
                try await model.importLocalAttachments(files.isEmpty ? batch.files : files, for: owner)
                store.take(files, from: batch.id)
                first = nil
                if files.count < batch.files.count {
                    issue = Labels.pick("一条消息放不下这么多，剩下的还在这里", english: "One message does not take that many. The rest are still here.")
                }
            } catch { issue = describe(error) }
        }
    }

    /// What was written to them on the page in the share sheet stands behind the words that are there already.
    private func write(_ words: String, to owner: ChatKey, _ model: AppModel) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines), workspace = model.workspace
        guard !words.isEmpty, workspace.key == owner else { return }
        if owner.chat == "@new" {
            let before = workspace.saved["first_message"].string()
            workspace.edit("first_message", .string(before.isEmpty ? words : before + "\n" + words))
        } else if model.conversation.key == owner {
            let before = model.conversation.draft
            model.conversation.edit(before.isEmpty ? words : before + "\n" + words)
        }
    }

    func discard(_ batch: MediaInbox.Batch) {
        guard first == batch, !busy else { return }
        try? store().discard(batch.id)
        first = nil
        scan()
    }
}

/// Files that wait for a conversation, under the head of every page that can take them or leads to one. They look like the attachment they
/// become.
struct IncomingStrip: View {
    enum Place { case main, conversation, new }

    let model: AppModel
    let place: Place
    @Environment(IncomingMedia.self) private var inbox
    @State private var removing = false

    private var destination: ChatKey? {
        guard model.workspace.ready, !model.workspace.busy, !model.busy,
              !model.expired, model.fixture == inbox.isDemo, let key = model.workspace.key, key.app == model.app,
              key.device == model.device?.id, key.scope == model.scope else { return nil }
        guard model.canAttachFiles(to: key), !model.workspace.importingAttachments else { return nil }
        if place == .new { return key.chat == "@new" && model.workspace.pane == "new" ? key : nil }
        return model.screen == .reading && model.workspace.pane == nil && model.conversation.key == key &&
            model.chat?.id == key.chat ? key : nil
    }

    var body: some View {
        if model.fixture == inbox.isDemo, !model.expired, let batch = inbox.first {
            let name = batch.files.first?.lastPathComponent ?? ""
            HStack(spacing: 10) {
                FileTypeIcon(name: name, size: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if batch.files.count > 1 {
                            Text(verbatim: "+\(batch.files.count - 1)").font(.subheadline).foregroundStyle(.secondary).fixedSize()
                        }
                    }
                    // Elsewhere the page itself says where they would go.
                    if place == .main { Text("选择对话或新建").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if inbox.busy { ProgressView() }
                else if place != .main {
                    let owner = destination
                    Button("添加到草稿") {
                        if let owner, destination == owner { inbox.attach(batch, to: owner, model: model) }
                    }
                    .disabled(owner == nil)
                    .buttonStyle(.borderedProminent).tint(Gilt.gold).foregroundStyle(.black)
                    .accessibilityIdentifier("incoming.attach")
                }
                Button { removing = true } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("移除")).disabled(inbox.busy)
                .confirmationDialog("移除待添加的附件？", isPresented: $removing) {
                    Button("移除", role: .destructive) { inbox.discard(batch) }
                    Button("取消", role: .cancel) {}
                }
            }
            .padding(.leading, 14).padding(.trailing, 3).padding(.vertical, 5)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 14).padding(.top, place == .new ? 14 : 4)
            .accessibilityElement(children: .contain).accessibilityIdentifier("incoming.files")
            .offset(y: lower)
        }
        if let text = inbox.issue {
            Button { inbox.issue = nil } label: {
                Label(text, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Palette.muted)
                    .padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(y: lower)
        }
    }

    /// The rows of a new conversation begin with air of their own. Part of it belongs above the files, or they would touch the grabber.
    private var lower: CGFloat { place == .new ? 10 : 0 }
}
