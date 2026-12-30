import Foundation
import TeleplyModel

/// Photos and files from the phone (spec 4.3 ＋, 8.1, T08; Android WorkspaceController importUri): each shows as a
/// tile at once, goes up to the computer with its length, and the send waits until every one is there. A failure
/// stays beside its tile with why; nothing is left out quietly (B10).
extension WorkspaceModel {
    /// Files of this size go up one after the other. Side by side they share the line, and the service gives up on each that is not
    /// through after two minutes.
    nonisolated static let heavy: Int64 = 4 * 1024 * 1024
    /// So many smaller ones at a time: a computer takes sixteen requests at once, whatever they are for.
    nonisolated static let abreast = 4

    /// Uploads [file], a copy this model now owns (it is deleted once sent or dropped), as [name]. A new
    /// conversation's files go up under its draft's request id.
    /// Where a picture's preview waits while it goes with a message (its tile, and tapped, Quick Look; user 10-27): the
    /// app's caches, not backed up. The system may clear them; the tile then shows its icon.
    nonisolated public static let photoFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("teleply-photos")

    /// [preview]: the file name of the picture's preview in [photoFolder], made by the app before the upload.
    public func importFile(_ file: URL, name: String, image: Bool, preview: String? = nil) {
        guard let key, let client, ready else {
            try? FileManager.default.removeItem(at: file)
            dropPreview(preview)
            return
        }
        guard Self.attachmentCount(current(key)) < Self.attachmentLimit else {
            try? FileManager.default.removeItem(at: file)
            dropPreview(preview)
            error = Self.attachmentLimitMessage
            return
        }
        enqueueAttachment(file, name: name, image: image, preview: preview, for: key, client: client)
    }

    // Detached from the view's lifetime, but always bound to the selected draft and client. The row's own number; nil: it cannot go
    // along, and [error] says why.
    @discardableResult
    func enqueueAttachment(_ file: URL, name: String, image: Bool, preview: String?, for key: ChatKey, client: RelayClient) -> String? {
        let catalog = self.catalog
        let generic = !catalog.isLegacy(key.app)
        let params = catalog.info(key.app).params
        if generic, key.chat == "@new", !catalog.caps(key.app).newAttachments {
            try? FileManager.default.removeItem(at: file)
            dropPreview(preview)
            error = "这个助手的新对话还不能带图片，建好后再发"
            return nil
        }
        let saved = current(key)
        let uploads = saved["uploads"].array
        let mostImages = generic ? params.maxImages : 5
        if image && uploads.filter({ $0["image"].bool() }).count >= mostImages {
            try? FileManager.default.removeItem(at: file)
            dropPreview(preview)
            error = String(format: NSLocalizedString("最多%lld张图片", bundle: .main, comment: ""), mostImages)
            return nil
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if generic, image, size > Int64(params.maxImageBytes) {
            try? FileManager.default.removeItem(at: file)
            dropPreview(preview)
            error = String(format: NSLocalizedString("图片超过 %lldMB，传不上去", bundle: .main, comment: ""),
                           params.maxImageBytes / (1024 * 1024))
            return nil
        }
        let local = newID()
        var next = saved.object
        var row: [String: JSONValue] = ["local": .string(local), "name": .string(name), "image": .bool(image), "status": "uploading",
                                        "size": .number(Double(size))]
        if let preview { row["preview"] = .string(preview) }
        next["uploads"] = .array(uploads + [.object(row)])
        keep(key, .object(next))
        if self.key == key { error = nil }
        let ahead = size >= Self.heavy ? heavyLine : lightLine.count < Self.abreast ? nil : lightLine[0]
        let task = Task { [weak self] in
            defer { AttachmentCopy.discard(file) }
            await ahead?.value
            let started = ContinuousClock.now
            let label = image ? "图片上传" : "文件上传"
            do {
                guard let self else { return }
                // Taken out while it waited for its turn.
                try Task.checkCancellation()
                let target = key.chat == "@new" ? try await self.ensureNewID(key, client) : key.chat
                try Task.checkCancellation()
                let meta = try await client.upload(device: key.device, app: key.app, chat: target, draft: key.chat == "@new", name: name,
                                                   file: file, size: size, image: image, catalog: catalog)
                try Task.checkCancellation()
                guard !meta["id"].string().isEmpty else { throw ReadFailure("上传失败") }
                self.timed(label, ContinuousClock.now - started, speedOutcome(meta))
                self.updateUpload(key, local) { row in
                    row["status"] = "ready"
                    row["meta"] = meta
                }
            } catch is CancellationError {
                self?.updateUpload(key, local) { row in
                    row["status"] = "failed"
                    row["error"] = "上传中断，请重新选择文件"
                }
            } catch {
                guard let self else { return }
                self.timed(label, ContinuousClock.now - started, (error as? ServiceFailure).map { "HTTP \($0.status)" } ?? "网络失败")
                self.updateUpload(key, local) { row in
                    row["status"] = "failed"
                    row["error"] = .string(describe(error))
                }
                if self.key == key { self.error = describe(error) }
            }
            self?.uploadTasks[local] = nil
        }
        uploadTasks[local] = task
        if size >= Self.heavy { heavyLine = task } else { lightLine = (lightLine + [task]).suffix(Self.abreast) }
        return local
    }

    /// A tile's ✕: its upload stops and only that row goes; the other attachments stay.
    public func removeUpload(_ local: String) {
        uploadTasks[local]?.cancel()
        uploadTasks[local] = nil
        guard let key else { return }
        let saved = current(key)
        for row in saved["uploads"].array where row["local"].string() == local { dropPreview(row["preview"].string()) }
        var next = saved.object
        next["uploads"] = .array(saved["uploads"].array.filter { $0["local"].string() != local })
        keep(key, .object(next))
    }

    /// A picture's preview goes with its row (removed, or sent).
    func dropPreview(_ name: String?) {
        guard let name, !name.isEmpty, !name.contains("/") else { return }
        try? FileManager.default.removeItem(at: Self.photoFolder.appendingPathComponent(name))
    }

    func updateUpload(_ key: ChatKey, _ local: String, _ change: (inout [String: JSONValue]) -> Void) {
        let saved = current(key)
        guard saved["uploads"].array.contains(where: { $0["local"].string() == local }) else { return }
        var next = saved.object
        next["uploads"] = .array(saved["uploads"].array.map { row in
            guard row["local"].string() == local, case .object(var fields) = row else { return row }
            change(&fields)
            return .object(fields)
        })
        keep(key, .object(next))
    }
}
