import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import TeleplyModel
import TeleplyState
#if DEBUG
import TeleplyDemo
#endif

/// What the system opens for 遥应 in its share sheet. It takes the files out of the other app's hands and shows the page (SharePage); what
/// becomes of them is in ShareModel. Requests are signed with the copy of the sign-in that the app left here (ShareVault).
final class ShareViewController: UIViewController {
    /// One file of the other app, in its order.
    private struct Source {
        let id: Int
        let provider: NSItemProvider
        let type: UTType
        let name: String
    }

    private let share = ShareViewController.model()
    private var waiting: [Source] = []
    private var loads: [Int: Progress] = [:]
    private var closed = false

    private static func model() -> ShareModel {
        Labels.language = Locale.current.language.languageCode?.identifier == "en" ? "en" : "zh-Hans"
        Hints.language = Labels.language
        TeleplyClient.version = AppVersion.short
        return ShareModel(container: MediaGroup.folder, vault: ShareVault()) { desk in
            #if DEBUG
            if desk.demo { return DemoTransport(world: DemoWorld(desk: DemoDesk(english: LaunchOptions.english))) }
            #endif
            return LoggedTransport.service()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 540, height: 640)
        view.backgroundColor = UIColor(NewPaper.color)
        let page = SharePage(share: share, hold: { [weak self] in self?.hold() },
                             guarded: { [weak self] in self?.isModalInPresentation = $0 }, close: { [weak self] in self?.close() })
            // Here nobody else says so, and the gold bar rests until the page is in front.
            .environment(\.scenePhase, .active)
        let host = UIHostingController(rootView: page)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(resume), name: .NSExtensionHostWillEnterForeground, object: nil)
        share.begin()
        take()
    }

    // MARK: The other app's files

    private func take() {
        let offered = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] }
        let kinds = offered.map { ($0, Self.kind($0)) }
        // What they are, not what they are called.
        note("\(offered.count): " + kinds.map { ($1?.identifier ?? "-") + ($0.suggestedName == nil ? "" : "+") }.joined(separator: " "))
        let wanted = kinds.compactMap { provider, type in type.map { (provider, $0) } }
        let sources = wanted.enumerated().map { id, pair in
            Source(id: id, provider: pair.0, type: pair.1, name: Self.name(pair.0, pair.1, wanted.count > 1 ? id + 1 : nil))
        }
        guard let (inbox, batch) = share.expect(sources.map(\.name)) else { return }
        waiting = Array(sources.prefix(share.items.count))
        // A few at a time: some apps have to fetch or pack every one of them first.
        for _ in 0..<3 {
            Task {
                while !closed, !waiting.isEmpty { await load(waiting.removeFirst(), inbox, batch) }
            }
        }
    }

    /// What to ask for: the recording or film itself before the picture on it, a Live Photo's still, a file before its address. Nil: a link
    /// or bare words.
    private static func kind(_ provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let files = types.filter {
            $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .directory)
                && (!$0.conforms(to: .plainText) || provider.suggestedName != nil)
        }
        if types.contains(.livePhoto), let still = files.first(where: { $0 != .livePhoto && $0.conforms(to: .image) }) { return still }
        // A recording in layers comes in a format of Apple's own too, which little else can open.
        return files.first { $0.preferredFilenameExtension == "m4a" } ?? files.first { $0.conforms(to: .audiovisualContent) }
            ?? files.first { $0.preferredFilenameExtension != nil } ?? files.first
            ?? (provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? .fileURL : nil)
    }

    /// What it is called until it is here: 语音备忘录 does not say before. [number]: which of several it is.
    private static func name(_ provider: NSItemProvider, _ type: UTType, _ number: Int?) -> String {
        if let name = provider.suggestedName, !name.isEmpty { return name }
        let kind: String
        if type.conforms(to: .audio) { kind = Labels.pick("录音", english: "Recording") }
        else if type.conforms(to: .audiovisualContent) { kind = Labels.pick("视频", english: "Video") }
        else if type.conforms(to: .image) { kind = Labels.pick("图片", english: "Image") }
        else { kind = Labels.pick("文件", english: "File") }
        return number.map { kind + " " + String($0) } ?? kind
    }

    private func load(_ source: Source, _ inbox: MediaInbox, _ batch: String) async {
        var reason: any Error = MediaInbox.Failure.unreadable, called: String?
        // Of a bare address a copy, or what is in it, is only the address once more (12-30).
        let bare = source.type == .fileURL
        let open: [ShareLanding.Way] = bare ? [.item] : ShareLanding.Way.allCases
        ways: for way in open {
            guard wants(source) else { return }
            let landing = ShareLanding(inbox: inbox, batch: batch, id: source.id, suggested: source.provider.suggestedName ?? called,
                                       name: source.name, ending: bare ? nil : source.type.preferredFilenameExtension, bare: bare)
            do {
                let file = try await fetch(source, way, landing)
                loads[source.id] = nil
                // The page gets far less memory than the app. Should it ever end for that, these are the last lines it leaves.
                note("\(source.id) \(way) .\(file.pathExtension) \(os_proc_available_memory() / 1_048_576) MB")
                keepNotes()
                return share.arrived(source.id, file)
            } catch {
                loads[source.id] = nil
                let turned = error as? ShareLanding.TurnedAway
                reason = turned?.reason ?? error
                called = turned?.name ?? called
                let bridged = reason as NSError, cause = bridged.userInfo[NSUnderlyingErrorKey] as? NSError
                note("\(source.id) \(way) \(bridged.domain) \(bridged.code)" + (cause.map { " \($0.domain) \($0.code)" } ?? ""))
                #if DEBUG
                if let turned { note(turned.place) }
                keepNotes()
                #endif
                // It has been read, and asking in another way brings the same file.
                switch reason {
                case MediaInbox.Failure.tooLarge, MediaInbox.Failure.empty: break ways
                default: continue
                }
            }
        }
        guard !closed else { return }
        share.lost(source.id, reason, called: called)
        keepNotes()
    }

    /// The page is there, and nobody has taken this file out.
    private func wants(_ source: Source) -> Bool { !closed && share.items.contains { $0.id == source.id } }

    /// The other app may take its file away as soon as a callback returns, so it is copied inside of it.
    private func fetch(_ source: Source, _ way: ShareLanding.Way, _ landing: ShareLanding) async throws -> URL {
        let type = source.type.identifier, answer = ShareAnswer()
        let watch = Task { await self.watch(source, answer) }
        defer { watch.cancel() }
        return try await withCheckedThrowingContinuation { done in
            answer.wait(done)
            switch way {
            case .copy:
                loads[source.id] = source.provider.loadFileRepresentation(forTypeIdentifier: type) { @Sendable file, error in
                    answer.give { landing.take(file, error) }
                }
            case .place:
                loads[source.id] = source.provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { @Sendable file, _, error in
                    answer.give { landing.read(file, error) }
                }
            case .item:
                source.provider.loadItem(forTypeIdentifier: type, options: nil) { @Sendable item, error in
                    answer.give { landing.unpack(item, error) }
                }
            case .bytes:
                loads[source.id] = source.provider.loadDataRepresentation(forTypeIdentifier: type) { @Sendable data, error in
                    answer.give { landing.unpack(data as NSData?, error) }
                }
            }
        }
    }

    /// Some apps never answer, and a few such files would hold up all the others. So one is not waited for any more when it was taken out,
    /// or when nothing has moved for two minutes: an app may take its time to pack a film or to fetch it from the cloud.
    private func watch(_ source: Source, _ answer: ShareAnswer) async {
        var moved = ContinuousClock.now, part = -1.0
        while !Task.isCancelled {
            let now = loads[source.id]?.fractionCompleted ?? 0
            if now != part { (moved, part) = (.now, now) }
            if !wants(source) || .now - moved > .seconds(120) {
                if answer.give({ .failure(CocoaError(.userCancelled)) }) { loads[source.id]?.cancel() }
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: Its life

    /// Asks the system for the time to finish what was begun, should the other app leave the screen meanwhile.
    private func hold() {
        guard let work = share.working else { return }
        let done = DispatchSemaphore(value: 0)
        Task {
            await work.value
            done.signal()
            note("\(share.stage)")
            keepNotes()
        }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "send") { @Sendable expired in
            // Called a second time when the time is up: that lets the first call go.
            if expired { done.signal() } else { done.wait() }
        }
    }

    @objc private func resume() {
        share.resume()
    }

    /// The system takes what is on the page away at once and lets the empty sheet go down. So the page fades into its paper just before.
    /// A keyboard goes before that, too: with it still up the whole sheet was gone for a moment and came back half way down (12-30).
    private func close() {
        guard !closed else { return }
        let over = finish(), typed = view.holdsKeyboard
        view.endEditing(true)
        let paper = UIView(frame: view.bounds)
        paper.backgroundColor = view.backgroundColor
        paper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        paper.alpha = 0
        view.addSubview(paper)
        UIView.animate(withDuration: 0.16) { paper.alpha = 1 }
        Task {
            try? await Task.sleep(for: .milliseconds(typed ? 340 : 170))
            if over {
                extensionContext?.completeRequest(returningItems: nil)
            } else {
                extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
    }

    /// Pulled down: the system ends the request itself.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !closed { finish() }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        note("memory")
        keepNotes()
    }

    /// True: what was shared is on the computer or in the app.
    @discardableResult private func finish() -> Bool {
        closed = true
        waiting = []
        for load in loads.values { load.cancel() }
        let last = share.stage
        share.cancel()
        note("closed \(last)")
        keepNotes()
        return last != .open
    }

    // MARK: 诊断记录

    private func note(_ line: String) { DiagnosticsLog.shared.note("share " + line) }

    private func keepNotes() { MediaGroup.notes = DiagnosticsLog.shared.recent.joined(separator: "\n") }
}

private extension UIView {
    /// Somebody writes in it.
    var holdsKeyboard: Bool { isFirstResponder || subviews.contains { $0.holdsKeyboard } }
}

/// The answer to one question for a file. Only the first one counts; a later one is not even looked at.
nonisolated private final class ShareAnswer: Sendable {
    private let asked = OSAllocatedUnfairLock<CheckedContinuation<URL, any Error>?>(initialState: nil)

    func wait(_ done: CheckedContinuation<URL, any Error>) {
        asked.withLock { $0 = done }
    }

    @discardableResult func give(_ file: () -> Result<URL, any Error>) -> Bool {
        let done = asked.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        done?.resume(with: file())
        return done != nil
    }
}

/// Where one file goes, for the callbacks that come from anywhere.
nonisolated private struct ShareLanding: Sendable {
    /// The ways to a file, tried one after the other: a copy made for us, the file where it lies, whatever else the other app gives, and
    /// last what is in the file. One that is only written when somebody asks for it may come in none of them: the system takes its copy
    /// away before it can be opened here (12-30).
    enum Way: CaseIterable, Sendable { case copy, place, item, bytes }

    /// It was there, but it does not come along; now it is known at least what it is called.
    struct TurnedAway: Error {
        let name: String
        let place: String
        let reason: any Error
    }

    let inbox: MediaInbox
    let batch: String
    let id: Int
    let suggested: String?
    /// For something that comes without a file of its own.
    let name: String
    let ending: String?
    /// The other app gives nothing but the address of its file.
    let bare: Bool

    func take(_ file: URL?, _ error: (any Error)?) -> Result<URL, any Error> {
        guard let file else { return .failure(error ?? MediaInbox.Failure.unreadable) }
        do {
            return .success(try inbox.copy(file, name: suggested, type: ending, to: batch, at: id))
        } catch {
            return .failure(TurnedAway(name: suggested ?? file.deletingPathExtension().lastPathComponent, place: file.path, reason: error))
        }
    }

    func read(_ file: URL?, _ error: (any Error)?) -> Result<URL, any Error> {
        guard let file else { return take(nil, error) }
        let allowed = file.startAccessingSecurityScopedResource()
        defer { if allowed { file.stopAccessingSecurityScopedResource() } }
        var refused: NSError?
        var result: Result<URL, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &refused) { result = take($0, nil) }
        return result ?? .failure(refused ?? MediaInbox.Failure.unreadable)
    }

    func unpack(_ item: (any NSSecureCoding)?, _ error: (any Error)?) -> Result<URL, any Error> {
        if let file = item as? URL { return read(file, error) }
        if bare { return read((item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }, error) }
        let data: Data?
        let kind: String?
        if let picture = item as? UIImage {
            data = picture.pngData()
            kind = "png"
        } else {
            data = item as? Data
            kind = ending
        }
        guard let data else { return take(nil, error) }
        let near = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: near) }
        do {
            try data.write(to: near)
            return .success(try inbox.copy(near, name: suggested ?? name, type: kind, to: batch, at: id))
        } catch {
            return .failure(error)
        }
    }
}
