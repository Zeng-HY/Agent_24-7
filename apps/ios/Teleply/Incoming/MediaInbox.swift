import Foundation
import UniformTypeIdentifiers

/// A provider's temporary URL is only valid in its completion block. Take a private,
/// bounded copy first, then atomically publish a whole selection, never a partial one.
nonisolated struct MediaInbox {
    static let itemLimit = 64 * 1024 * 1024
    static let fileLimit = 20
    static let groupID = "group.com.pocketagentdesk.teleply.media"

    struct Batch: Sendable, Equatable {
        let folder: URL
        let files: [URL]
    }

    enum Failure: Error {
        case unavailable, unsupported, tooMany, tooLarge, invalid, occupied
    }

    let root: URL

    static func open() throws -> Self {
        let fm = FileManager.default
        guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw Failure.unavailable
        }
        return try Self(container: container)
    }

    init(container: URL) throws {
        var folder = container.appendingPathComponent("MediaInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        root = folder.standardizedFileURL.resolvingSymlinksInPath()
    }

    func begin(count: Int) throws -> URL {
        guard count > 0, count <= Self.fileLimit else { throw Failure.tooMany }
        let entries = try FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.creationDateKey, .isSymbolicLinkKey])
        var pending = 0
        for entry in entries where validFolder(entry) {
            let values = try entry.resourceValues(forKeys: [.creationDateKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { continue }
            if let created = values.creationDate, Date().timeIntervalSince(created) > 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: entry)
            } else if entry.pathExtension == "ready" { pending += 1 }
        }
        guard pending < 5 else { throw Failure.occupied }
        let temporary = root.appendingPathComponent(UUID().uuidString + ".partial", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        return temporary
    }

    private func validFolder(_ folder: URL) -> Bool {
        let parent = folder.deletingLastPathComponent().standardizedFileURL
        return parent.path == root.path && ["ready", "partial"].contains(folder.pathExtension)
            && UUID(uuidString: folder.deletingPathExtension().lastPathComponent) != nil
    }

    func copy(_ source: URL, name suggested: String?, type: UTType? = nil, to folder: URL, index: Int) throws {
        guard source.isFileURL, validFolder(folder), folder.pathExtension == "partial",
              (0..<Self.fileLimit).contains(index) else { throw Failure.invalid }
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { throw Failure.invalid }
        guard let length = attributes.fileSize, length > 0 else { throw Failure.invalid }
        guard length <= Self.itemLimit else { throw Failure.tooLarge }

        let filename = (suggested ?? source.lastPathComponent) as NSString
        let suffixes = [source.pathExtension, filename.pathExtension, type?.preferredFilenameExtension ?? "",
                        attributes.contentType?.preferredFilenameExtension ?? ""]
        let ext = suffixes.map({ $0.lowercased() }).first { ext in
            !ext.isEmpty && ext != "tmp" && ext.count < 24 &&
              ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        } ?? ""
        let bad = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let raw = (filename.lastPathComponent as NSString).deletingPathExtension
        let clean = String(raw.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).prefix(60))
        let item = folder.appendingPathComponent(String(format: "%02d", index), isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: item, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
        let target = item.appendingPathComponent((clean.isEmpty ? "Attachment" : clean) + (ext.isEmpty ? "" : "." + ext))
        guard fm.createFile(atPath: target.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw Failure.invalid
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var total = 0
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            total += data.count
            guard total <= Self.itemLimit else { throw Failure.tooLarge }
            try output.write(contentsOf: data)
        }
        guard total == length else { throw Failure.invalid }
        try output.synchronize()
    }

    func finish(_ folder: URL, count: Int) throws {
        guard validFolder(folder), folder.pathExtension == "partial", (1...Self.fileLimit).contains(count),
              try files(in: folder).count == count else { throw Failure.invalid }
        let target = root.appendingPathComponent(folder.deletingPathExtension().lastPathComponent + ".ready", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: target)
    }

    private func files(in folder: URL) throws -> [URL] {
        let fm = FileManager.default
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.enumerated().map { index, part in
                guard index < Self.fileLimit, part.lastPathComponent == String(format: "%02d", index),
                      part.resolvingSymlinksInPath().path == part.path else { throw Failure.invalid }
                let contents = try fm.contentsOfDirectory(at: part, includingPropertiesForKeys: nil)
                guard contents.count == 1, let url = contents.first,
                      url.resolvingSymlinksInPath().path == url.path,
                      try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.invalid }
                return url
            }
    }

    func next() throws -> Batch? {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])
            .filter { validFolder($0) && $0.pathExtension == "ready" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.1 < $1.1 }
        for (folder, created) in entries {
            guard folder.resolvingSymlinksInPath().path == folder.path else { continue }
            if Date().timeIntervalSince(created) > 24 * 60 * 60 { discard(folder); continue }
            guard let files = try? files(in: folder), !files.isEmpty else { continue }
            return Batch(folder: folder, files: files)
        }
        return nil
    }

    func discard(_ folder: URL) {
        guard validFolder(folder), folder.resolvingSymlinksInPath().path == folder.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
