import AVFoundation
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import Synchronization
import TeleplyModel
import TeleplyState
import UniformTypeIdentifiers

/// Ask for the media itself, never the poster image an audio/video provider may also offer.
/// A Live Photo retains the original still-photo behaviour.
nonisolated private func preferredAsset(_ identifiers: [String], photos: Bool) -> UTType {
    let types = identifiers.compactMap { UTType($0) }
    let still = types.first { $0 != .livePhoto && $0.conforms(to: .image) }
    if types.contains(.livePhoto), let still { return still }
    if let media = types.first(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) || $0.conforms(to: .audio) }) {
        return media
    }
    if let still { return still }
    return photos ? .image : types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) } ?? .data
}

nonisolated private func providerName(_ suggested: String?, url: URL, type: UTType) -> String {
    let source = url.lastPathComponent
    let name = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let leaf = name.isEmpty ? source : name
    let suffix = (leaf as NSString).pathExtension
    let family: UTType?
    if type.conforms(to: .movie) || type.conforms(to: .video) { family = .movie }
    else if type.conforms(to: .audio) { family = .audio }
    else if type.conforms(to: .image) { family = .image }
    else { family = nil }
    guard let family else { return droppedName(suggested, fileName: source) }
    // File providers sometimes supply a UUID with no extension. The delivered representation
    // wins when Photos has changed format; keep an original, compatible suffix otherwise.
    let actual = [url.pathExtension, suffix].first { ext in
        guard !ext.isEmpty, let format = UTType(filenameExtension: ext) else { return false }
        return format.conforms(to: family) || (family == .movie && format.conforms(to: .video))
    } ?? type.preferredFilenameExtension ?? url.pathExtension
    guard !actual.isEmpty, suffix.lowercased() != actual.lowercased() else { return leaf }
    let oldType = UTType(filenameExtension: suffix)
    let replace = oldType?.conforms(to: .audiovisualContent) == true || oldType?.conforms(to: .image) == true || leaf == source
    return (replace ? (leaf as NSString).deletingPathExtension : leaf) + "." + actual
}

/// A staged copy that goes the photo way (the list 手机文件 used before 12-15).
nonisolated func stagedIsPhoto(_ copy: URL) -> Bool {
    UTType(filenameExtension: copy.pathExtension)?.conforms(to: .image) == true
        && ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp"].contains(copy.pathExtension.lowercased())
}

/// The temporary provider URL expires when this callback returns. Copy file-to-file inside it.
@MainActor private func stageProvider(_ provider: NSItemProvider, photos: Bool) async throws -> (URL, Bool) {
    let type = preferredAsset(provider.registeredTypeIdentifiers, photos: photos)
    let suggested = provider.suggestedName
    let media = type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audio)
    return try await withCheckedThrowingContinuation { done in
        _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, _ in
            do {
                guard let url else { throw ReadFailure("无法读取所选文件，请重新选择") }
                let delivered = UTType(filenameExtension: url.pathExtension)
                let isMedia = media || delivered?.conforms(to: .audiovisualContent) == true
                let name = providerName(suggested, url: url, type: isMedia && !media ? delivered ?? type : type)
                let copy = try AttachmentCopy.stage(url, name: name)
                done.resume(returning: (copy, !isMedia && (photos || stagedIsPhoto(copy))))
            } catch { done.resume(throwing: error) }
        }
    }
}

/// Shrinks a large JPEG or HEIF photo to at most 2560 px on its long edge before upload; PNG, GIF and WebP stay as-is.
nonisolated func shrunkForUpload(_ file: URL) -> URL {
    let ext = file.pathExtension.lowercased()
    guard ["jpg", "jpeg", "heic", "heif"].contains(ext) else { return file }
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
          max(width, height) > 2560 else { return file }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 2560,
        kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return file }
    let base = file.deletingPathExtension().lastPathComponent
    let output = file.deletingLastPathComponent().appendingPathComponent("\(base)-2560.jpg")
    guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return file
    }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        try? FileManager.default.removeItem(at: output)
        return file
    }
    try? FileManager.default.removeItem(at: file)
    return output
}

// The coordinator's callback captures the reference, not a noncopyable Mutex.
nonisolated private final class DocumentReadResult: Sendable {
    let value = Mutex<Result<URL, any Error>?>(nil)
}

/// Document providers may need to download a cloud item before a coordinated read.
nonisolated private func stageDocument(_ url: URL) throws -> URL {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    var problem: NSError?
    let result = DocumentReadResult()
    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { local in
        let copy = Result { try AttachmentCopy.stage(local, name: url.lastPathComponent) }
        result.value.withLock { $0 = copy }
    }
    guard let answer = result.value.withLock({ $0 }) else { throw ReadFailure("无法读取所选文件，请重新选择") }
    return try answer.get()
}

/// The menu can move between the collapsed bar and the editor. Only the presenter owns a picker.
@Observable @MainActor
final class AttachmentSession {
    enum Source { case photos, files, camera }
    struct Batch: Identifiable {
        let id = UUID()
        let key: ChatKey
        let source: Source
        let limit: Int
        let videosOnly: Bool
    }
    struct MenuTarget {
        let key: ChatKey
        let app: String
        let onNew: Bool
    }
    var menu: MenuTarget?
    var shown: Batch?
    private var importing: UUID?
    private var work: Task<Void, Never>?
    var busy: Bool { menu != nil || shown != nil || importing != nil }

    func open(_ source: Source, for key: ChatKey?, model: AppModel) {
        let workspace = model.workspace
        guard shown == nil, importing == nil, let key, model.canAttachFiles(to: key),
              !workspace.importingAttachments else { return }
        menu = nil
        let cap = model.isGeneric(key.app) ? model.catalog.info(key.app).params.maxImages : 5
        let left = cap - workspace.saved["uploads"].array.filter { $0["image"].bool() }.count
        guard workspace.remainingAttachments > 0 else {
            workspace.error = WorkspaceModel.attachmentLimitMessage
            return
        }
        if source == .camera, left <= 0 {
            workspace.error = LF("最多%lld张图片", cap)
            return
        }
        if source == .camera {
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                workspace.error = "这台手机没有可用的相机"
                return
            }
            let access = AVCaptureDevice.authorizationStatus(for: .video)
            guard access != .denied, access != .restricted else {
                workspace.error = "没有相机权限：到 设置 → 遥应 里打开相机；也可以从手机照片里选"
                return
            }
        }
        shown = Batch(key: key, source: source, limit: workspace.remainingAttachments, videosOnly: left <= 0)
    }

    func cancel() {
        menu = nil
        shown = nil
        // A dismissed picker contributes no files. An accepted batch already belongs to the
        // original workspace and may finish after the user changes conversation.
        work = nil
        importing = nil
    }

    enum Pick {
        case photo(NSItemProvider), file(URL), shot(UIImage), dropped(NSItemProvider)

        @MainActor func copy() async throws -> AttachmentCopy {
            let source: URL
            let image: Bool
            switch self {
            case .photo(let provider):
                (source, image) = try await stageProvider(provider, photos: true)
            case .dropped(let provider):
                (source, image) = try await stageProvider(provider, photos: false)
            case .file(let url):
                source = try await Task.detached(priority: .userInitiated) { try stageDocument(url) }.value
                image = stagedIsPhoto(source)
            case .shot(let photo):
                guard let data = photo.jpegData(compressionQuality: 0.9) else { throw ReadFailure("无法读取所选文件，请重新选择") }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-upload-" + UUID().uuidString)
                source = folder.appendingPathComponent("拍照-\(Int(Date().timeIntervalSince1970)).jpg")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: source)
                } catch {
                    AttachmentCopy.discard(source)
                    throw ReadFailure("无法读取所选文件，请重新选择")
                }
                image = true
            }
            guard image else { return AttachmentCopy(file: source, image: false) }
            return await Task.detached(priority: .userInitiated) {
                let upload = shrunkForUpload(source)
                return AttachmentCopy(file: upload, image: true, preview: AttachmentCopy.photoPreview(of: upload))
            }.value
        }
    }

    /// Reserve the whole selection synchronously before the first async provider read, so a
    /// send cannot slip between two picks. Transfer in picker order even when iCloud is slow.
    static func importPicks(_ picks: [Pick], for key: ChatKey, model: AppModel,
                            finished: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        let batch: AttachmentBatch
        do {
            batch = try model.beginAttachmentImport(for: key, count: picks.count)
        } catch {
            if model.workspace.key == key { model.workspace.error = describe(error) }
            finished()
            return nil
        }
        return Task { @MainActor in
            defer { finished() }
            var files = [AttachmentCopy]()
            do {
                for pick in picks {
                    try Task.checkCancellation()
                    files.append(try await pick.copy())
                }
                try model.finishAttachmentImport(files, for: batch)
            } catch {
                model.workspace.discardCopies(files)
                model.workspace.abandonImport(batch, error: describe(error))
            }
        }
    }

    func finish(_ batch: Batch, _ picks: [Pick], model: AppModel) {
        guard shown?.id == batch.id else { return }
        shown = nil
        guard !picks.isEmpty, model.workspace.key == batch.key else { return }
        importing = batch.id
        work = Self.importPicks(picks, for: batch.key, model: model) { [weak self] in
            guard let self, self.importing == batch.id else { return }
            self.importing = nil
            self.work = nil
        }
    }
}

/// A single callback delivers the final ordered selection, including an empty selection on cancel.
private struct PhotoSelection: UIViewControllerRepresentable {
    let limit: Int
    let videosOnly: Bool
    let finish: ([PHPickerResult]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var options = PHPickerConfiguration()
        options.filter = videosOnly ? .videos : .any(of: [.images, .videos])
        options.selectionLimit = limit
        options.selection = .ordered
        options.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: options)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let finish: ([PHPickerResult]) -> Void
        init(_ finish: @escaping ([PHPickerResult]) -> Void) { self.finish = finish }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) { finish(results) }
    }
}

struct AttachmentPresenter: ViewModifier {
    let model: AppModel
    let session: AttachmentSession
    /// The plus shows its menu itself (AttachButton with onNew); only the pickers stand here.
    var menuAtPlus = false

    func body(content: Content) -> some View {
        let batch = session.shown
        return content
            .environment(session)
            .modifier(AttachmentMenu(model: model, session: session, here: !menuAtPlus))
            .fullScreenCover(item: Binding(get: { session.shown }, set: { next in
                if next == nil, batch?.id == session.shown?.id { session.shown = nil }
            })) { request in
                switch request.source {
                case .photos:
                    PhotoSelection(limit: request.limit, videosOnly: request.videosOnly) { results in
                        session.finish(request, results.map { .photo($0.itemProvider) }, model: model)
                    }.ignoresSafeArea()
                case .camera:
                    CameraPicker { image in
                        session.finish(request, image.map { [.shot($0)] } ?? [], model: model)
                    }.ignoresSafeArea()
                case .files:
                    FileSelection { urls in
                        session.finish(request, urls.map { .file($0) }, model: model)
                    }.ignoresSafeArea()
                }
            }
            .onChange(of: model.workspace.key) { session.cancel() }
            .onChange(of: model.desk.bindingID) { session.cancel() }
    }
}

/// What the plus offers. The system lets it spring from the view this is put on.
private struct AttachmentMenu: ViewModifier {
    let model: AppModel
    let session: AttachmentSession
    let here: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("添加附件或引用", isPresented: Binding(
            get: { here && session.menu != nil }, set: { if !$0 { session.menu = nil } }
        ), presenting: session.menu) { target in
            options(target)
        }
    }

    @ViewBuilder private func options(_ target: AttachmentSession.MenuTarget) -> some View {
        let key = target.key, app = target.app
        let workspace = model.workspace
        let enabled = model.canAttachFiles(to: key) && !workspace.importingAttachments
        if (model.isGeneric(app) && target.onNew) || model.offersAttachments(app) {
            Button("拍照", systemImage: "camera") { session.open(.camera, for: key, model: model) }.disabled(!enabled)
            Button("照片和视频", systemImage: "photo.on.rectangle") { session.open(.photos, for: key, model: model) }
                .disabled(!enabled).accessibilityIdentifier("手机照片")
        }
        Button("手机文件", systemImage: "doc") { session.open(.files, for: key, model: model) }
            .disabled(!enabled).accessibilityHint(Text("可选择录音、视频和其他文件"))
        Button("从电脑选择文件", systemImage: "desktopcomputer") { if workspace.key == key { workspace.openPicker("remote") } }
        Button("引用对话", systemImage: "bubble.left.and.bubble.right") { if workspace.key == key { workspace.openPicker("chat") } }
        if model.allowsSkills(app) {
            Button("引用技能", systemImage: "wand.and.stars") { if workspace.key == key { workspace.openPicker("skill") } }
        }
    }
}

private struct FileSelection: UIViewControllerRepresentable {
    let finish: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: ([URL]) -> Void
        init(_ finish: @escaping ([URL]) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
    }
}

struct AttachButton: View {
    let model: AppModel
    let app: String
    let enabled: Bool
    var onNew = false
    var onBlack = false
    var lead: CGFloat? = nil
    @Environment(AttachmentSession.self) private var shared: AttachmentSession?
    @State private var local = AttachmentSession()

    var body: some View {
        if let shared {
            menu(shared)
        } else {
            menu(local).modifier(AttachmentPresenter(model: model, session: local))
        }
    }

    @ViewBuilder private func menu(_ session: AttachmentSession) -> some View {
        let workspace = model.workspace
        let key = workspace.key
        let generic = model.isGeneric(app)
        if !generic || !onNew || model.catalog.caps(app).newAttachments {
            Button {
                guard let key, key == workspace.key, !session.busy else { return }
                session.menu = AttachmentSession.MenuTarget(key: key, app: app, onNew: onNew)
            } label: {
                Image(systemName: "plus")
                    .scaledFont(19, .medium)
                    .foregroundStyle(onBlack ? Color.primary : Palette.muted)
                    .padding(.leading, lead ?? 0)
                    .frame(width: onBlack ? 50 : 44, height: onBlack ? 50 : 44, alignment: lead == nil ? .center : .leading)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled || session.busy || workspace.importingAttachments)
            .accessibilityLabel(Text("添加附件或引用"))
            // Outside of the line above: what it disables would be disabled in the menu as well.
            .modifier(AttachmentMenu(model: model, session: session, here: onNew))
        }
    }
}

/// The system camera (photo only); the shot comes back as an image, a cancel as nil.
struct CameraPicker: UIViewControllerRepresentable {
    let done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(finish: done)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (UIImage?) -> Void

        init(finish: @escaping (UIImage?) -> Void) {
            self.finish = finish
        }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            finish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            finish(nil)
        }
    }
}

/// The attachments and references inside a card (spec 8.1, 8.2): each removable; one going up says so, one that
/// failed says why. A picture shows itself and opens large when tapped (user 10-27).
struct AttachmentTiles: View {
    let workspace: WorkspaceModel
    let saved: JSONValue
    var control: JSONValue = .null
    @State private var looking: URL?

    private struct ImageWarning {
        let currentName: String
        let replacement: (provider: String, id: String, name: String)?
    }

    var body: some View {
        let uploads = saved["uploads"].array
        let references = saved["references"].array
        if workspace.importingAttachments {
            ProgressView().controlSize(.small).frame(minHeight: 44).accessibilityLabel(Text("上传中"))
        }
        if !uploads.isEmpty || !references.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let warning = deepSeekImageWarning(uploads: uploads) {
                    HStack(spacing: 6) {
                        Text(LF("%@ 看不了图片", warning.currentName))
                            .captionFont()
                            .foregroundStyle(Palette.warning)
                            .lineLimit(2)
                        if let target = warning.replacement {
                            Button(LF("换成 %@", target.name)) {
                                var settings: [String: JSONValue] = ["provider": .string(target.provider), "model": .string(target.id)]
                                let effort = control["settings"]["reasoningEffort"].string()
                                if !effort.isEmpty { settings["reasoningEffort"] = .string(effort) }
                                workspace.action("deepseek/model", ["settings": .object(settings)])
                            }
                            .buttonStyle(PillStyle(kind: .text, minHeight: 32))
                            .disabled(workspace.busy)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(uploads.enumerated()), id: \.offset) { index, row in
                            let status = row["status"].string()
                            let failed = status != "ready" && status != "uploading" && status != "checking"
                            let preview = row["preview"].string().isEmpty ? nil : WorkspaceModel.photoFolder.appendingPathComponent(row["preview"].string())
                            let statusText: String? = status == "ready" ? nil
                                : failed ? (row["error"].string().isEmpty ? L("上传失败") : row["error"].string()) : L("上传中")
                            Tile(symbol: row["image"].bool() ? "photo" : "doc", name: row["name"].string(),
                                 status: statusText,
                                 failed: failed, removeLabel: LF("移除附件 %@", row["name"].string()),
                                 markName: row["image"].bool() ? nil : row["name"].string(),
                                 preview: preview, look: { looking = $0 }) {
                                workspace.removeUpload(row["local"].string())
                            }
                            .accessibilityIdentifier("composer.attachment.\(index)")
                        }
                        ForEach(Array(references.enumerated()), id: \.offset) { _, reference in
                            let kind = reference["kind"].string()
                            let name = reference["name"].string().isEmpty ? reference["title"].string() : reference["name"].string()
                            let symbol = kind == "skill" ? "wand.and.stars" : kind == "chat" ? "bubble.left" : kind == "folder" ? "folder" : "doc"
                            Tile(symbol: symbol, name: name, status: nil, failed: false, removeLabel: LF("移除引用 %@", name),
                                 markName: symbol == "doc" ? name : nil) {
                                workspace.removeReference(reference["id"].string())
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
                .quickLookPreview($looking)
            }
        }
    }

    private func deepSeekImageWarning(uploads: [JSONValue]) -> ImageWarning? {
        guard let key = workspace.key, key.app == "deepseek",
              control["images"] == .bool(false),
              uploads.contains(where: { $0["image"].bool() }) else { return nil }
        let catalog = workspace.catalogs["deepseek-models|\(key.device)"] ?? .null
        let currentId = control["settings"]["model"].string()
        var currentName = currentId
        var replacement: (provider: String, id: String, name: String)?
        for group in catalog["groups"].array {
            let provider = group["id"].string()
            for row in group["models"].array {
                let id = row["id"].string()
                let name = row["name"].string().isEmpty ? id : row["name"].string()
                if id == currentId { currentName = name }
                if replacement == nil, row["images"] == .bool(true) {
                    replacement = (provider, id, name)
                }
            }
        }
        return ImageWarning(currentName: currentName, replacement: replacement)
    }
}

private struct Tile: View {
    let symbol: String
    let name: String
    let status: String?
    let failed: Bool
    let removeLabel: String
    /// A file's own name, when its type's mark is drawn instead of [symbol] (§4.2).
    var markName: String? = nil
    /// A picture's preview: shown in place of its icon and name, opened large when tapped.
    var preview: URL?
    var look: (URL) -> Void = { _ in }
    let remove: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 6) {
            if let preview, let thumbnail {
                Button { look(preview) } label: {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4)
                .accessibilityLabel(Text(LF("放大看 %@", name)))
            } else if let markName {
                FileTypeIcon(name: markName, size: 24)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(failed ? Palette.danger : Palette.muted)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                if thumbnail == nil {
                    // The whole name: two files of a job often differ only in their last words.
                    Text(name)
                        .captionFont()
                        .foregroundStyle(Palette.ink)
                }
                if let status {
                    Text(L(status))
                        .scaledFont(11, relativeTo: .caption2)
                        .foregroundStyle(failed ? Palette.danger : Palette.muted)
                        .lineLimit(1)
                }
            }
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(removeLabel))
        }
        .padding(.leading, thumbnail == nil ? 10 : 4)
        .frame(maxWidth: 200, alignment: .leading)
        .background(failed ? Palette.stopFill : Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(status.map { LF("%@，%@", name, L($0)) } ?? name))
        // Drawn small from the preview, away from the screen.
        .task(id: preview) {
            thumbnail = nil
            guard let preview else { return }
            let image = await UIImage(contentsOfFile: preview.path)?.byPreparingThumbnail(ofSize: CGSize(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = image }
        }
    }
}

/// The one page a picker pushes: the computer file the workspace holds.
private struct PickedFile: Hashable {}

/// 引用对话, 引用技能 and 从电脑选择文件 (web references-ui.js, files-ui.js; Android ReferencesPane, RemotePane): a
/// search, the matches, a page more. A computer folder opens; a computer file opens its page, to save it to the phone
/// or add it to the message (Android 1.0.2); the folder itself can be referred to. Picking a reference closes the
/// sheet; the conversation or the new-conversation sheet behind stays as it was.
struct PickerSheet: View {
    let model: AppModel
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let workspace = model.workspace
        // Under a computer file's page, its folder as it was listed.
        let name = workspace.picker == "file" ? "remote" : workspace.picker ?? ""
        let data = workspace.picker == "file" ? workspace.folderListing : workspace.data
        NavigationStack(path: filePath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if workspace.paneBusy && workspace.picker != "file" { ProgressView().frame(maxWidth: .infinity) }
                    if let error = workspace.paneError, workspace.picker != "file" {
                        Text(L(error))
                            .noteFont()
                            .foregroundStyle(Palette.danger)
                    }
                    if name == "remote" {
                        remote(data)
                    } else {
                        references(name, data)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(LK(name == "remote" ? "从电脑选择文件" : name == "skill" ? "引用技能" : "引用对话"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
            .navigationDestination(for: PickedFile.self) { _ in
                FilePage(model: model)
            }
        }
        .presentationBackground(Palette.sheet)
    }

    /// A computer file's page is pushed over its folder; the system back returns to the folder.
    private var filePath: Binding<[PickedFile]> {
        Binding(get: { model.workspace.picker == "file" ? [PickedFile()] : [] },
                set: { if $0.isEmpty && model.workspace.picker == "file" { model.workspace.leaveComputerFile() } })
    }

    @ViewBuilder
    private func references(_ name: String, _ data: JSONValue) -> some View {
        let workspace = model.workspace
        let items = data["items"].array
        HStack(spacing: 8) {
            TextField("", text: $query, prompt: Text(L(name == "skill" ? "搜索技能" : "搜索对话")).foregroundStyle(Palette.muted))
                .submitLabel(.search)
                .onSubmit { workspace.refresh(name, query: query) }
                .fieldBox()
                .accessibilityLabel(Text(L(name == "skill" ? "搜索技能" : "搜索对话")))
            Button("搜索") { workspace.refresh(name, query: query) }
                .buttonStyle(PillStyle())
                .disabled(workspace.paneBusy)
        }
        if name == "skill" {
            Button("重新读取") { workspace.refresh(name, query: query, fresh: true) }
                .buttonStyle(PillStyle(kind: .text))
                .disabled(workspace.paneBusy)
            let note = skillNote(data, items: items, busy: workspace.paneBusy, failed: workspace.paneError != nil)
            if !note.isEmpty {
                Text(note)
                    .noteFont()
                    .foregroundStyle(Palette.muted)
            }
            if data["page_reset"].bool() {
                Text("技能列表已变化，已返回第一页。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
            }
        }
        if !items.isEmpty {
            rows(items) { reference in
                let title = reference["name"].string().isEmpty ? reference["title"].string() : reference["name"].string()
                let detail = reference["description"].string()
                return (title, detail.isEmpty ? nil : detail, "plus.circle", nil)
            } pick: { reference in
                workspace.addReference(reference)
                dismiss()
            }
        } else if !workspace.paneBusy && workspace.paneError == nil && data.has("items") && name == "chat" {
            Text("没有找到匹配的对话。")
                .noteFont()
                .foregroundStyle(Palette.muted)
        }
        if data["has_more"].bool() {
            Button("下一页") { workspace.refresh(name, query: query, offset: data["next_offset"].string()) }
                .buttonStyle(PillStyle(kind: .text))
                .disabled(workspace.paneBusy)
        }
    }

    private func skillNote(_ data: JSONValue, items: [JSONValue], busy: Bool, failed: Bool) -> String {
        let status = data["scan_status"].string()
        if failed && !items.isEmpty { return "刷新失败，以下仍是上次读取的结果。" }
        if busy { return items.isEmpty ? "正在读取技能…" : "正在读取，以下暂为上次结果。" }
        if status == "failed" { return "技能读取失败，请重试；若仍失败，请检查电脑端技能配置。" }
        if status == "partial" { return items.isEmpty ? "已加载的技能中没有匹配项，部分来源未能读取。" : "部分技能未能读取，其余技能仍可选择。" }
        if !failed && data.has("items") && items.isEmpty { return "未找到匹配技能。" }
        return ""
    }

    @ViewBuilder
    private func remote(_ data: JSONValue) -> some View {
        let workspace = model.workspace
        let path = data["path"].string()
        if !path.isEmpty {
            Text(path)
                .noteFont()
                .foregroundStyle(Palette.muted)
                .textSelection(.enabled)
        }
        HStack(spacing: 8) {
            if !data["parent"].string().isEmpty {
                Button("上一级") { workspace.refresh("remote", query: data["parent"].string()) }
                    .buttonStyle(PillStyle())
            }
            if data["folder"].isObject {
                Button("引用此文件夹") {
                    workspace.addReference(data["folder"])
                    dismiss()
                }
                .buttonStyle(PillStyle())
            }
        }
        .disabled(workspace.paneBusy)
        let items = data["items"].array
        if !items.isEmpty {
            rows(items) { row in
                let file = row["kind"].string() == "file"
                return (row["name"].string(), file && row.has("size") ? byteSize(row["size"].int64()) : nil,
                        file ? "doc" : "folder", file ? row["name"].string() : nil)
            } pick: { row in
                if row["kind"].string() == "file" {
                    workspace.computerFile(row)
                } else {
                    workspace.refresh("remote", query: row["path"].string())
                }
            }
        }
        if data["has_more"].bool() {
            Button("下一页") { workspace.refresh("remote", query: path, offset: data["next_offset"].string()) }
                .buttonStyle(PillStyle(kind: .text))
                .disabled(workspace.paneBusy)
        }
    }

    /// The rows of a list, in one grouped card (web .setting-group). A file shows its type's mark (§4.2); a folder, a
    /// conversation or a skill keeps its own symbol.
    private func rows(_ items: [JSONValue], label: @escaping (JSONValue) -> (String, String?, String, String?),
                      pick: @escaping (JSONValue) -> Void) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 52) }
                let (title, detail, symbol, mark) = label(item)
                Button {
                    pick(item)
                } label: {
                    HStack(spacing: 12) {
                        if let mark {
                            FileTypeIcon(name: mark, size: 24)
                                .frame(width: 24)
                        } else {
                            Image(systemName: symbol)
                                .font(.system(size: 17))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 24)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .bodyFont()
                                .foregroundStyle(Palette.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let detail {
                                Text(detail)
                                    .captionFont()
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle(radius: 0, pressed: Palette.groupPressed))
                .disabled(model.workspace.paneBusy)
            }
        }
        .background(Palette.controlFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Files dragged in from another app (12-15): on iPhone (iOS 15 on: hold a file, switch apps with another finger)
/// and on iPad beside another app. Each is copied in the way 手机文件 copies, then goes to the draft open at the drop.
struct AttachmentDrop: ViewModifier {
    let model: AppModel
    let app: String
    /// The new conversation's first message rather than an open conversation's draft.
    var onNew = false
    @State private var targeted = false

    /// Only where ＋ offers 手机文件 and the workspace holds this view's draft: an open conversation's, or the new
    /// conversation's (a new assistant's only with new_attachments, as its ＋ shows).
    private var allowed: Bool {
        guard let key = model.workspace.key, key.app == app, model.canAttachFiles(to: key),
              !model.workspace.importingAttachments else { return false }
        if onNew {
            return key.chat == "@new" && model.workspace.pane == "new"
                && !(model.isGeneric(app) && !model.catalog.caps(app).newAttachments)
        }
        return key.chat != "@new" && model.offersAttachments(app)
    }

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.item], isTargeted: $targeted) { providers in
                let files = providers.filter { provider in
                    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
                    return isDroppedFile(suggestedName: provider.suggestedName,
                                         isFolder: types.contains { $0.conforms(to: .directory) },
                                         hasNonTextData: types.contains { $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .url) })
                }
                guard !files.isEmpty, allowed else { return false }
                guard let key = model.workspace.key else { return false }
                return AttachmentSession.importPicks(files.map { .dropped($0) }, for: key, model: model) != nil
            }
            .overlay {
                if targeted && allowed {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Palette.page.opacity(0.85))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.accent, lineWidth: 2))
                        .overlay { Text("松手把文件加到这条消息").font(.headline).foregroundStyle(Palette.accent) }
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
    }

}

extension View {
    /// See AttachmentDrop.
    func attachmentDrop(model: AppModel, app: String, onNew: Bool = false) -> some View {
        modifier(AttachmentDrop(model: model, app: app, onNew: onNew))
    }
}
