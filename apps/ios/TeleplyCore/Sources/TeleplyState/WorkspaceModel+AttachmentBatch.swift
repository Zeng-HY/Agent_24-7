import Foundation
import TeleplyModel
#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import ImageIO
import UniformTypeIdentifiers
#endif

/// A private, file-backed copy. The picker or sharing inbox retains ownership of its source.
public nonisolated struct AttachmentCopy: Sendable {
    public let file: URL
    public let image: Bool
    public let preview: String?

    public init(file: URL, image: Bool, preview: String? = nil) {
        self.file = file
        self.image = image
        self.preview = preview
    }

    /// Validate before copying and again before queuing. Do not follow links, import directories,
    /// or allow a provider's suggested name to choose a destination outside the staging directory.
    public static func size(of file: URL) throws -> Int64 {
        guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost",
              let info = try? FileManager.default.attributesOfItem(atPath: file.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let bytes = (info[.size] as? NSNumber)?.int64Value else { throw ReadFailure("无法读取所选文件，请重新选择") }
        guard bytes > 0 else { throw ReadFailure("文件是空的，没有上传") }
        guard bytes <= RelayClient.fileLimit else { throw ReadFailure("文件超过 64MB，中转一次最多传 64MB") }
        return bytes
    }

    public static func stage(_ source: URL, name: String? = nil) throws -> URL {
        let expected = try size(of: source)
        let leaf = (name ?? source.lastPathComponent).replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        guard !leaf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              leaf != ".", leaf != "..", !leaf.contains("\0") else { throw ReadFailure("无法读取所选文件，请重新选择") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("teleply-upload-" + UUID().uuidString, isDirectory: true)
        let target = folder.appendingPathComponent(leaf)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.copyItem(at: source, to: target)
            guard try size(of: target) == expected else { throw ReadFailure("无法读取所选文件，请重新选择") }
            return target
        } catch {
            discard(target)
            throw (error as? ReadFailure) ?? ReadFailure("无法读取所选文件，请重新选择")
        }
    }

    static func isPicture(_ file: URL) -> Bool {
        ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp"].contains(file.pathExtension.lowercased())
    }

    /// What was left behind when the system ended the app in the middle of an upload.
    static func sweep(now: Date = Date()) {
        let fm = FileManager.default, place = fm.temporaryDirectory
        for name in (try? fm.contentsOfDirectory(atPath: place.path)) ?? [] where name.hasPrefix("teleply-upload-") {
            let folder = place.appendingPathComponent(name)
            guard let last = (try? fm.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(last) > 86_400 else { continue }
            try? fm.removeItem(at: folder)
        }
    }

    /// Only supported still-image formats take the photo route. In particular an audio or video
    /// track with cover artwork must remain the original file, with its original name and bytes.
    /// [shrink]: a photo goes along the size the app's own photos have.
    static func localFile(_ source: URL, shrink: Bool = false) throws -> AttachmentCopy {
        let file = try stage(source)
        guard isPicture(file) else { return AttachmentCopy(file: file, image: false) }
        #if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
        guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetCount(input) > 0, let identifier = CGImageSourceGetType(input),
              UTType(identifier as String)?.conforms(to: .image) == true else {
            discard(file)
            throw ReadFailure("这张照片没读出来，请换一张或从手机文件里选")
        }
        let photo = shrink ? shrunk(file) : file
        return AttachmentCopy(file: photo, image: true, preview: photoPreview(of: photo))
        #else
        return AttachmentCopy(file: file, image: true)
        #endif
    }

    #if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    /// Shrinks a large JPEG or HEIF photo to at most 2560 px on its long edge before upload; PNG, GIF and WebP stay as-is.
    public static func shrunk(_ file: URL) -> URL {
        guard ["jpg", "jpeg", "heic", "heif"].contains(file.pathExtension.lowercased()) else { return file }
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

    /// A picture's preview for its tile and Quick Look: at most 1600 px, written to WorkspaceModel.photoFolder. Its file
    /// name, or nil when the picture cannot be read (the tile then shows its icon).
    public static func photoPreview(of file: URL) -> String? {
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
    #endif

    public static func discard(_ file: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: file)
        let parent = file.deletingLastPathComponent()
        let prefix = "teleply-upload-"
        guard parent.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(parent.lastPathComponent.dropFirst(prefix.count))) != nil,
              parent.deletingLastPathComponent().standardizedFileURL.path == fm.temporaryDirectory.standardizedFileURL.path,
              (try? fm.contentsOfDirectory(atPath: parent.path))?.isEmpty == true else { return }
        try? fm.removeItem(at: parent)
    }
}

/// A reservation blocks a partial send while the provider is preparing one or more files.
public struct AttachmentBatch {
    fileprivate let id: UUID
    fileprivate let generation: Int
    fileprivate let expected: Int
    public let key: ChatKey
}

extension WorkspaceModel {
    public static let attachmentLimit = 20
    public static var attachmentLimitMessage: String {
        Labels.pick("每条消息最多附 20 个文件或文件夹", english: "Up to 20 files or folders per message.")
    }

    static func attachmentCount(_ saved: JSONValue) -> Int {
        saved["uploads"].array.count + saved["references"].array.filter {
            ["file", "folder"].contains($0["kind"].string())
        }.count
    }

    public var remainingAttachments: Int { max(0, Self.attachmentLimit - Self.attachmentCount(saved)) }

    public func abandonImport(_ batch: AttachmentBatch, error problem: String? = nil) {
        guard attachmentImports[batch.key] == batch.id else { return }
        attachmentImports[batch.key] = nil
        guard let problem, batch.generation == clientGeneration else { return }
        if key == batch.key && ready { error = problem }
        else { importFailures[batch.key] = problem }
    }

    public func discardCopies(_ files: [AttachmentCopy]) {
        for item in files {
            AttachmentCopy.discard(item.file)
            dropPreview(item.preview)
        }
    }

    fileprivate func queue(_ files: [AttachmentCopy], for batch: AttachmentBatch) throws {
        let owner = batch.key
        guard files.count == batch.expected, attachmentImports[owner] == batch.id, batch.generation == clientGeneration,
              let client, owner.scope == key?.scope, owner.device == key?.device, modes[owner] == synthetic else {
            throw ReadFailure("当前会话已变化，未恢复附件")
        }
        let snapshot = current(owner)
        guard Self.attachmentCount(snapshot) + files.count <= Self.attachmentLimit else {
            throw ReadFailure(Self.attachmentLimitMessage)
        }
        let legacy = catalog.isLegacy(owner.app)
        let params = catalog.info(owner.app).params
        let cap = legacy ? 5 : params.maxImages
        let pictures = snapshot["uploads"].array.filter { $0["image"].bool() }
        guard pictures.count + files.filter(\.image).count <= cap else {
            throw ReadFailure(String(format: NSLocalizedString("最多%lld张图片", bundle: .main, comment: ""), cap))
        }
        let imageLimit = legacy ? RelayClient.imageLimit : Int64(params.maxImageBytes)
        var total = pictures.reduce(Int64(0)) { $0 + max($1["size"].int64(), $1["meta"]["original_size"].int64()) }
        for item in files {
            let size = try AttachmentCopy.size(of: item.file)
            if item.image {
                guard size <= imageLimit else {
                    throw ReadFailure(String(format: NSLocalizedString("图片超过 %lldMB，传不上去", bundle: .main, comment: ""),
                                             imageLimit / (1024 * 1024)))
                }
                total += size
            }
        }
        guard total <= 50 * 1024 * 1024 else { throw ReadFailure("图片合计不能超过50MB") }
        // No suspension from validation through reserving every tile. A later callback always updates its own id.
        for item in files {
            enqueueAttachment(item.file, name: item.file.lastPathComponent, image: item.image,
                              preview: item.preview, for: owner, client: client)
        }
        abandonImport(batch)
    }
}

extension AppModel {
    public func canAttachFiles(to owner: ChatKey) -> Bool {
        guard workspace.key == owner, workspace.ready, !workspace.busy, !expired,
              owner.scope == scope, owner.device == device?.id, owner.app == app else { return false }
        if owner.chat == "@new" {
            return workspace.pane == "new" && sideChatApps.contains(owner.app) &&
                (catalog.isLegacy(owner.app) || catalog.caps(owner.app).newAttachments)
        }
        guard screen == .reading, chat?.id == owner.chat, conversation.key == owner, !isNewPage(owner.chat),
              offersSend(owner.app), offersAttachments(owner.app) else { return false }
        let caps = conversation.control.capabilitiesNow
        return !caps.has("attachments") || caps["attachments"].bool()
    }

    /// Those of [files], in their order, that the next message of [owner] still takes.
    public func fitting(_ files: [URL], for owner: ChatKey) -> [URL] {
        let draft = workspace.current(owner)
        var places = WorkspaceModel.attachmentLimit - WorkspaceModel.attachmentCount(draft)
        var pictures = (catalog.isLegacy(owner.app) ? 5 : catalog.info(owner.app).params.maxImages)
            - draft["uploads"].array.filter { $0["image"].bool() }.count
        return files.filter { file in
            let picture = AttachmentCopy.isPicture(file)
            guard places > 0, !picture || pictures > 0 else { return false }
            places -= 1
            if picture { pictures -= 1 }
            return true
        }
    }

    public func beginAttachmentImport(for owner: ChatKey, count: Int) throws -> AttachmentBatch {
        guard canAttachFiles(to: owner), !workspace.importingAttachments else { throw ReadFailure("当前会话已变化，未恢复附件") }
        guard count > 0 else { throw ReadFailure("无法读取所选文件，请重新选择") }
        guard count <= workspace.remainingAttachments else { throw ReadFailure(WorkspaceModel.attachmentLimitMessage) }
        let batch = AttachmentBatch(id: UUID(), generation: clientGeneration, expected: count, key: owner)
        workspace.attachmentImports[owner] = batch.id
        return batch
    }

    /// On success the workspace owns the copies. A failure leaves every copy with the caller.
    public func finishAttachmentImport(_ copies: [AttachmentCopy], for batch: AttachmentBatch) throws {
        try Task.checkCancellation()
        guard !copies.isEmpty, !expired, batch.generation == clientGeneration, scope == batch.key.scope,
              device?.id == batch.key.device else { throw ReadFailure("当前会话已变化，未恢复附件") }
        if workspace.key == batch.key && batch.key.chat != "@new" && workspace.ready && !canAttachFiles(to: batch.key) {
            throw ReadFailure("当前会话已变化，未恢复附件")
        }
        if batch.key.chat == "@new", !catalog.isLegacy(batch.key.app), !catalog.caps(batch.key.app).newAttachments {
            throw ReadFailure("此助手不支持附带材料，请返回检查")
        }
        try workspace.queue(copies, for: batch)
    }

    /// Local files already accepted by the person in the app. Audio and video use ordinary file
    /// references. Supported photos retain their original filename and use the image API.
    /// No send, creation, transcription or source deletion here.
    public func importLocalAttachments(_ urls: [URL], for owner: ChatKey) async throws {
        let batch = try beginAttachmentImport(for: owner, count: urls.count)
        var copies: [AttachmentCopy] = []
        do {
            for source in urls {
                try Task.checkCancellation()
                let copy = try await Task.detached(priority: .userInitiated) { try AttachmentCopy.localFile(source) }.value
                copies.append(copy)
            }
            try finishAttachmentImport(copies, for: batch)
        } catch {
            workspace.discardCopies(copies)
            workspace.abandonImport(batch, error: describe(error))
            throw error
        }
    }
}
