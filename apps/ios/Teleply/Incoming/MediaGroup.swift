import Foundation
import TeleplyModel

/// The folder that the app and its page in the system's share sheet both reach (TeleplyShare). Each has a sandbox of its own besides.
nonisolated enum MediaGroup {
    static let id = "group.com.pocketagentdesk.teleply.media"

    static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) }

    /// What the page did the last time, for 诊断记录. Lies with the rest of what the two leave each other and goes with it at 退出登录.
    static var notes: String? {
        get { place.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        set {
            guard let place, let newValue else { return }
            try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(newValue.utf8).write(to: place, options: .atomic)
        }
    }

    private static var place: URL? { folder?.appendingPathComponent("Share/notes.txt") }
}

nonisolated extension MediaInbox {
    static func open() throws -> MediaInbox {
        guard let folder = MediaGroup.folder else { throw Failure.unavailable }
        return try MediaInbox(container: folder)
    }
}
