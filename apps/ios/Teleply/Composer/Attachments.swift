import AVFoundation
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import TeleplyModel
import TeleplyState
import UniformTypeIdentifiers

/// A copy of a picked photo or file in a folder of our own, which the workspace uploads and then deletes.
nonisolated func stageUpload(_ source: URL, name: String? = nil) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-upload-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appendingPathComponent(name ?? source.lastPathComponent)
    try FileManager.default.copyItem(at: source, to: target)
    return target
}

/// A staged copy that goes the photo way (the list 手机文件 used before 12-15).
nonisolated func stagedIsPhoto(_ copy: URL) -> Bool {
    UTType(filenameExtension: copy.pathExtension)?.conforms(to: .image) == true
        && ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp"].contains(copy.pathExtension.lowercased())
}

/// A dragged item copied into a folder of our own (like stageUpload): the system's copy is gone once its callback returns.
nonisolated func stageDropped(_ provider: NSItemProvider) async -> URL? {
    let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
    let suggested = provider.suggestedName
    return await withCheckedContinuation { done in
        _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            done.resume(returning: url.flatMap { try? stageUpload($0, name: droppedName(suggested, fileName: $0.lastPathComponent)) })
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

/// The staged copy goes to the draft that was open when it was picked or dropped, or away. A picture first gets its
/// preview for the tile (made away from the screen: a large photo takes a moment).
@MainActor
func handStaged(_ file: URL, image: Bool, model: AppModel, openedFor: ChatKey?) async {
    let upload: URL
    if image {
        upload = await Task.detached { shrunkForUpload(file) }.value
    } else {
        upload = file
    }
    guard !Task.isCancelled, model.workspace.key == openedFor else {
        try? FileManager.default.removeItem(at: upload.deletingLastPathComponent())
        return
    }
    var preview: String?
    if image { preview = await Task.detached { photoPreview(of: upload) }.value }
    guard !Task.isCancelled, model.workspace.key == openedFor else {
        try? FileManager.default.removeItem(at: upload.deletingLastPathComponent())
        if let preview { try? FileManager.default.removeItem(at: WorkspaceModel.photoFolder.appendingPathComponent(preview)) }
        return
    }
    model.workspace.importFile(upload, name: upload.lastPathComponent, image: image, preview: preview)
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
        guard shown == nil, importing == nil, let key, key == workspace.key, workspace.ready else { return }
        menu = nil
        let cap = model.isGeneric(key.app) ? model.catalog.info(key.app).params.maxImages : 5
        let left = cap - workspace.saved["uploads"].array.filter { $0["image"].bool() }.count
        if source != .files, left <= 0 {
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
        shown = Batch(key: key, source: source, limit: left)
    }

    func cancel() {
        menu = nil
        shown = nil
        work?.cancel()
        work = nil
        importing = nil
    }

    enum Pick {
        case photo(NSItemProvider), file(URL), shot(UIImage)

        func copy() async -> URL? {
            switch self {
            case .photo(let provider):
                let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
                return await withCheckedContinuation { done in
                    _ = provider.loadFileRepresentation(forTypeIdentifier: type ?? UTType.image.identifier) { url, _ in
                        done.resume(returning: url.flatMap { try? stageUpload($0) })
                    }
                }
            case .file(let url):
                return await Task.detached {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try? stageUpload(url)
                }.value
            case .shot(let image):
                guard let data = image.jpegData(compressionQuality: 0.9) else { return nil }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-upload-" + UUID().uuidString)
                let file = folder.appendingPathComponent("拍照-\(Int(Date().timeIntervalSince1970)).jpg")
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: file)
                    return file
                } catch { return nil }
            }
        }
    }

    func finish(_ batch: Batch, _ picks: [Pick], model: AppModel) {
        guard shown?.id == batch.id else { return }
        shown = nil
        guard !picks.isEmpty, model.workspace.key == batch.key else { return }
        importing = batch.id
        work = Task {
            defer {
                if importing == batch.id { importing = nil; work = nil }
            }
            var problem: String?
            for pick in picks {
                guard !Task.isCancelled, model.workspace.key == batch.key else { return }
                guard let file = await pick.copy() else {
                    problem = batch.source == .files ? "无法读取所选文件，请重新选择" : "这张照片没读出来，请换一张或从手机文件里选"
                    continue
                }
                await handStaged(file, image: batch.source != .files || stagedIsPhoto(file), model: model, openedFor: batch.key)
                if let error = model.workspace.error { problem = error }
            }
            if !Task.isCancelled, model.workspace.key == batch.key, let problem { model.workspace.error = problem }
        }
    }
}

/// A single callback delivers the final ordered selection, including an empty selection on cancel.
private struct PhotoSelection: UIViewControllerRepresentable {
    let limit: Int
    let finish: ([PHPickerResult]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var options = PHPickerConfiguration()
        options.filter = .images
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

    func body(content: Content) -> some View {
        let batch = session.shown
        return content
            .environment(session)
            .confirmationDialog("添加附件或引用", isPresented: Binding(
                get: { session.menu != nil }, set: { if !$0 { session.menu = nil } }
            ), presenting: session.menu) { target in
                options(target)
            }
            .fullScreenCover(item: Binding(get: { session.shown }, set: { next in
                if next == nil, batch?.id == session.shown?.id { session.shown = nil }
            })) { request in
                switch request.source {
                case .photos:
                    PhotoSelection(limit: request.limit) { results in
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

    @ViewBuilder private func options(_ target: AttachmentSession.MenuTarget) -> some View {
        let key = target.key, app = target.app
        let workspace = model.workspace
        if (model.isGeneric(app) && target.onNew) || model.offersAttachments(app) {
            Button("拍照", systemImage: "camera") { session.open(.camera, for: key, model: model) }
            Button("手机照片", systemImage: "photo.on.rectangle") { session.open(.photos, for: key, model: model) }
        }
        Button("手机文件", systemImage: "doc") { session.open(.files, for: key, model: model) }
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
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item])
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
                    .frame(width: onBlack ? 50 : 44, height: onBlack ? 50 : 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled || session.busy)
            .accessibilityLabel(Text("添加附件或引用"))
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
                    .frame(width: 32, height: 36)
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
            guard let preview else { return }
            thumbnail = await UIImage(contentsOfFile: preview.path)?.byPreparingThumbnail(ofSize: CGSize(width: 120, height: 120))
        }
    }
}

/// A picture's preview for its tile and Quick Look: at most 1600 px, written to WorkspaceModel.photoFolder. Its file
/// name, or nil when the picture cannot be read (the tile then shows its icon).
nonisolated func photoPreview(of file: URL) -> String? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: 1600]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let folder = WorkspaceModel.photoFolder
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = UUID().uuidString + ".jpg"
    guard let target = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(target) ? name : nil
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
        guard model.workspace.ready, let key = model.workspace.key, key.app == app else { return false }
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
                let openedFor = model.workspace.key
                Task { await importDropped(files, openedFor: openedFor) }
                return true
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

    private func importDropped(_ providers: [NSItemProvider], openedFor: ChatKey?) async {
        if providers.count > dropMost {
            model.workspace.error = LF("一次最多拖入 %lld 个文件，另外 %lld 个没加", dropMost, providers.count - dropMost)
        }
        for provider in providers.prefix(dropMost) {
            guard let copy = await stageDropped(provider) else {
                model.workspace.error = L("无法读取拖入的文件，请从「手机文件」里选")
                continue
            }
            await handStaged(copy, image: stagedIsPhoto(copy), model: model, openedFor: openedFor)
        }
    }
}

extension View {
    /// See AttachmentDrop.
    func attachmentDrop(model: AppModel, app: String, onNew: Bool = false) -> some View {
        modifier(AttachmentDrop(model: model, app: app, onNew: onNew))
    }
}
