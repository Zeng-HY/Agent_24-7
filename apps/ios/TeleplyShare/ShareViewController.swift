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
        /// What to ask for, the best first.
        let types: [UTType]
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
        let kinds = offered.map { ($0, Self.kinds($0)) }
        // What they are, not what they are called.
        let what = kinds.map { provider, types -> String in
            let forms = types.isEmpty ? "-" : types.map(\.identifier).joined(separator: "/")
            return provider.suggestedName == nil ? forms : forms + "+"
        }
        note("\(offered.count): " + what.joined(separator: " "))
        let wanted = kinds.filter { !$0.1.isEmpty }
        let sources = wanted.enumerated().map { id, pair in
            Source(id: id, provider: pair.0, types: pair.1, name: Self.name(pair.0, pair.1[0], wanted.count > 1 ? id + 1 : nil))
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

    /// What to ask for: the recording or film itself before the picture on it, a Live Photo's still, a file before its address. None: a link
    /// or bare words.
    private static func kinds(_ provider: NSItemProvider) -> [UTType] {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        let files = types.filter {
            $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .directory)
                && (!$0.conforms(to: .plainText) || provider.suggestedName != nil)
        }
        let address = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? [UTType.fileURL] : []
        let still = types.contains(.livePhoto) ? files.first { $0 != .livePhoto && $0.conforms(to: .image) } : nil
        // A recording in layers comes in a format of Apple's own too, which little else can open.
        guard let best = still ?? files.first(where: { $0.preferredFilenameExtension == "m4a" })
            ?? files.first(where: { $0.conforms(to: .audiovisualContent) }) ?? files.first(where: { $0.preferredFilenameExtension != nil })
            ?? files.first else { return address }
        // Should it not come: the same in another form, never the picture on a recording instead of the recording.
        let forms = files.filter { form in
            form != best && form != .livePhoto
                && [UTType.image, .audiovisualContent].allSatisfy { form.conforms(to: $0) == best.conforms(to: $0) }
        }
        return [best] + forms + address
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
        let own = await address(source)
        forms: for (at, type) in source.types.enumerated() {
            // An app that did not answer at all has nothing to say about another form either.
            if at > 0, (reason as? CocoaError)?.code == .userCancelled { break }
            // Of a bare address a copy, or what is in it, is only the address once more (12-30).
            let ways: [ShareLanding.Way] = type == .fileURL ? [.item] : at == 0 ? ShareLanding.Way.allCases : [.copy, .item]
            for way in ways {
                guard wants(source) else { return }
                let landing = ShareLanding(inbox: inbox, batch: batch, id: source.id, type: type,
                                           suggested: source.provider.suggestedName ?? called, name: own ?? source.name)
                do {
                    let file = try await fetch(source, type, way, landing)
                    loads[source.id] = nil
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    // The page gets far less memory than the app. Should it ever end for that, these are the last lines it leaves.
                    note("\(source.id) \(at)\(way) .\(file.pathExtension) \(size) B, \(os_proc_available_memory() / 1_048_576) MB")
                    keepNotes()
                    return share.arrived(source.id, file)
                } catch {
                    loads[source.id] = nil
                    let turned = error as? ShareLanding.TurnedAway
                    reason = turned?.reason ?? error
                    called = turned?.name ?? called
                    let bridged = reason as NSError, cause = bridged.userInfo[NSUnderlyingErrorKey] as? NSError
                    note("\(source.id) \(at)\(way) \(bridged.domain) \(bridged.code)" + (cause.map { " \($0.domain) \($0.code)" } ?? ""))
                    #if DEBUG
                    if let turned { note(turned.place) }
                    keepNotes()
                    #endif
                    // It has been read, and asking in another way brings the same file.
                    switch reason {
                    case MediaInbox.Failure.tooLarge, MediaInbox.Failure.empty: break forms
                    default: continue
                    }
                }
            }
        }
        guard !closed else { return }
        share.lost(source.id, reason, called: called)
        keepNotes()
    }

    /// What a file is called where it lies, if the other app does not say it otherwise.
    private func address(_ source: Source) async -> String? {
        guard source.provider.suggestedName == nil, source.types.count > 1, source.types.last == .fileURL else { return nil }
        let answer = ShareAnswer()
        let limit = Task {
            try? await Task.sleep(for: .seconds(3))
            answer.give { .failure(CocoaError(.userCancelled)) }
        }
        defer { limit.cancel() }
        let file = try? await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, any Error>) in
            answer.wait(done)
            source.provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, _ in
                let found = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                answer.give {
                    guard let found else { return .failure(MediaInbox.Failure.unreadable) }
                    return .success(found)
                }
            }
        }
        return file?.lastPathComponent
    }

    /// The page is there, and nobody has taken this file out.
    private func wants(_ source: Source) -> Bool { !closed && share.items.contains { $0.id == source.id } }

    /// The other app may take its file away as soon as a callback returns, so it is copied inside of it.
    private func fetch(_ source: Source, _ kind: UTType, _ way: ShareLanding.Way, _ landing: ShareLanding) async throws -> URL {
        let type = kind.identifier, answer = ShareAnswer()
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
    /// What the other app calls it.
    let type: UTType
    let suggested: String?
    /// For something that comes without a file or a name of its own.
    let name: String

    /// The other app gives nothing but the address of its file.
    private var bare: Bool { type == .fileURL }
    private var ending: String? { bare ? nil : type.preferredFilenameExtension }

    /// An address under the name of something else: a recording, say, that is only a line about where it lies. Words and lists may mean it.
    private func hollow(_ file: URL) -> Bool {
        !bare && !type.conforms(to: .text) && !type.conforms(to: .propertyList) && MediaInbox.isAddress(file)
    }

    func take(_ file: URL?, _ error: (any Error)?) -> Result<URL, any Error> {
        guard let file else { return .failure(error ?? MediaInbox.Failure.unreadable) }
        guard !hollow(file) else { return .failure(MediaInbox.Failure.unreadable) }
        let own = file.deletingPathExtension().lastPathComponent
        // The system calls a file without a name by its kind: "Apple MPEG-4 音频".
        let known = suggested ?? (own == type.localizedDescription ? name : nil)
        do {
            return .success(try inbox.copy(file, name: known, type: ending, to: batch, at: id))
        } catch {
            return .failure(TurnedAway(name: known ?? own, place: file.path, reason: error))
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
            guard !hollow(near) else { throw MediaInbox.Failure.unreadable }
            return .success(try inbox.copy(near, name: suggested ?? name, type: kind, to: batch, at: id))
        } catch {
            return .failure(error)
        }
    }
}
