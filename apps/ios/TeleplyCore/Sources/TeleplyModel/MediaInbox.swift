import Foundation

/// Files that other apps hand over, on their way into a message: a folder that the app and its page in the system's share sheet both
/// reach. All of a selection is copied before the app sees any of it. What was written to it on that page lies beside it.
public struct MediaInbox: Sendable {
    public static let fileLimit = 20
    /// Nobody came for them in all this time.
    static let life: TimeInterval = 7 * 86_400
    /// A selection that was never finished is of no use to anybody.
    static let brokenLife: TimeInterval = 86_400
    /// Its presence says that the selection is complete; it holds the words.
    private static let mark = "words.txt"
    /// Its date says when the page that sends the selection was last at work.
    private static let beat = "sending"
    /// A page that was not heard of for this long has gone.
    static let beatLife: TimeInterval = 45
    private static let place = "MediaInbox"

    public struct Batch: Sendable, Equatable {
        public let id: String
        public let files: [URL]
        public let words: String
    }

    public enum Failure: Error, Equatable {
        /// The folder both can reach is not there.
        case unavailable
        case tooMany, tooLarge, empty, unreadable
    }

    private let root: URL
    private let now: @Sendable () -> Date

    public init(container: URL, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.now = now
        var folder = container.appendingPathComponent(Self.place, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? folder.setResourceValues(flags)
        #endif
        root = folder
    }

    /// Signed out: nothing waits for the next one who signs in.
    public static func clear(container: URL) {
        try? FileManager.default.removeItem(at: container.appendingPathComponent(place, isDirectory: true))
    }

    // MARK: Coming in

    /// A new selection, which the app does not see yet.
    public func begin() throws -> String {
        sweep()
        let id = UUID().uuidString
        try FileManager.default.createDirectory(at: root.appendingPathComponent(id, isDirectory: true), withIntermediateDirectories: false)
        return id
    }

    /// Copies one file into [batch]; the other app may take its own away right afterwards. [suggested]: the name the other app gave it,
    /// [type] the ending that its kind usually has.
    @discardableResult
    public func copy(_ source: URL, name suggested: String? = nil, type: String? = nil, to batch: String, at index: Int) throws -> URL {
        guard let folder = folder(batch), source.isFileURL else { throw Failure.unreadable }
        guard (0..<Self.fileLimit).contains(index) else { throw Failure.tooMany }
        let fm = FileManager.default
        let size = try Self.size(source)
        guard size > 0 else { throw Failure.empty }
        guard size <= RelayClient.fileLimit else { throw Failure.tooLarge }
        let place = folder.appendingPathComponent(Self.slot(index), isDirectory: true)
        try? fm.removeItem(at: place)
        try fm.createDirectory(at: place, withIntermediateDirectories: false)
        let target = place.appendingPathComponent(Self.name(source.lastPathComponent, suggested: suggested, type: type))
        do {
            do {
                try fm.copyItem(at: source, to: target)
            } catch {
                // It may be read, but not with everything that hangs on it.
                try? fm.removeItem(at: target)
                try Self.pour(source, into: target)
            }
            guard try Self.size(target) == size else { throw Failure.unreadable }
        } catch {
            try? fm.removeItem(at: place)
            throw error
        }
        return target
    }

    public func remove(at index: Int, from batch: String) {
        guard let folder = folder(batch), (0..<Self.fileLimit).contains(index) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.slot(index), isDirectory: true))
    }

    /// From now on the app sees them, with [words]. May be said again with other words.
    public func finish(_ batch: String, words: String = "") throws {
        guard let folder = folder(batch), !files(in: folder).isEmpty else { throw Failure.empty }
        try Data(words.utf8).write(to: folder.appendingPathComponent(Self.mark), options: .atomic)
    }

    /// The page sends this selection now, and the app leaves it alone. Said again every few seconds: should the page be ended, the app
    /// has it after all.
    public func hold(_ batch: String) {
        guard let folder = folder(batch) else { return }
        try? Data().write(to: folder.appendingPathComponent(Self.beat), options: .atomic)
    }

    public func release(_ batch: String) {
        guard let folder = folder(batch) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(Self.beat))
    }

    /// Something of it is still there: nobody took it over or threw it away.
    public func has(_ batch: String) -> Bool { folder(batch).map { !files(in: $0).isEmpty } ?? false }

    // MARK: Going out

    /// A page is sending one right now. What becomes of it is known in a moment.
    public var sending: Bool { ids().contains { finished($0) && held($0) } }

    /// The oldest selection that waits for the app. [posted]: those whose message has gone out already.
    public func next(except posted: Set<String> = []) -> Batch? {
        sweep()
        let waiting = ids().filter { finished($0) && !held($0) && !posted.contains($0) }.map { ($0, born($0)) }.sorted { $0.1 < $1.1 }
        for (id, _) in waiting {
            guard let folder = folder(id) else { continue }
            let files = files(in: folder)
            guard !files.isEmpty else { continue }
            let words = (try? String(contentsOf: folder.appendingPathComponent(Self.mark), encoding: .utf8)) ?? ""
            return Batch(id: id, files: files, words: words)
        }
        return nil
    }

    /// These have gone into a message. What is left goes on waiting.
    public func take(_ files: [URL], from batch: String) {
        guard let folder = folder(batch) else { return }
        for file in files {
            if let index = Int(file.deletingLastPathComponent().lastPathComponent) { remove(at: index, from: batch) }
        }
        if self.files(in: folder).isEmpty { discard(batch) }
    }

    public func discard(_ batch: String) {
        guard let folder = folder(batch) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Not the thing itself but a few letters that say where it lies: an app may hand these out in its place, and nobody could open what
    /// goes out then.
    public static func isAddress(_ file: URL) -> Bool {
        guard let size = try? size(file), size <= 4096, let data = try? Data(contentsOf: file) else { return false }
        let start = Data("file://".utf8)
        return data.starts(with: start) || data.starts(with: Data("bplist".utf8)) && data.range(of: start) != nil
    }

    // MARK: Inside

    /// Only a file has one: no folder, and no link to something elsewhere.
    private static func size(_ file: URL) throws -> Int64 {
        do {
            let info = try FileManager.default.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular, let size = info[.size] as? NSNumber else { throw Failure.unreadable }
            return size.int64Value
        } catch let failure as Failure {
            throw failure
        } catch {
            // Some apps let theirs be read, but not be asked about.
            guard let handle = try? FileHandle(forReadingFrom: file) else { throw error }
            defer { try? handle.close() }
            return Int64(try handle.seekToEnd())
        }
    }

    /// Nothing but its bytes, a little at a time: the page in the share sheet has not much memory.
    private static func pour(_ source: URL, into target: URL) throws {
        let from = try FileHandle(forReadingFrom: source)
        defer { try? from.close() }
        try Data().write(to: target)
        let to = try FileHandle(forWritingTo: target)
        defer { try? to.close() }
        func more() throws -> Bool {
            guard let part = try from.read(upToCount: 1 << 18), !part.isEmpty else { return false }
            try to.write(contentsOf: part)
            return true
        }
        #if canImport(ObjectiveC)
        while try autoreleasepool(invoking: more) {}
        #else
        while try more() {}
        #endif
    }

    private static func slot(_ index: Int) -> String { index < 10 ? "0\(index)" : String(index) }

    /// Only ever a folder of this one: the name of a selection is a plain number and never leads anywhere else.
    private func folder(_ id: String) -> URL? {
        UUID(uuidString: id) == nil ? nil : root.appendingPathComponent(id, isDirectory: true)
    }

    private func ids() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] }

    private func finished(_ id: String) -> Bool {
        guard let folder = folder(id) else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.mark).path)
    }

    private func held(_ id: String) -> Bool {
        guard let mark = folder(id)?.appendingPathComponent(Self.beat),
              let last = (try? FileManager.default.attributesOfItem(atPath: mark.path))?[.modificationDate] as? Date else { return false }
        return abs(now().timeIntervalSince(last)) < Self.beatLife
    }

    private func born(_ name: String) -> Date {
        let info = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)
        return info?[.creationDate] as? Date ?? info?[.modificationDate] as? Date ?? now()
    }

    private func sweep() {
        for name in ids() where now().timeIntervalSince(born(name)) > (finished(name) ? Self.life : Self.brokenLife) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    /// The addresses are put together here from the names. Those that the system lists begin differently from the folder's own on a
    /// phone (/private/var and /var), and comparing the two once kept every single file out.
    private func files(in folder: URL) -> [URL] {
        let fm = FileManager.default
        return (0..<Self.fileLimit).compactMap { index in
            let place = folder.appendingPathComponent(Self.slot(index), isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: place.path), names.count == 1 else { return nil }
            let file = place.appendingPathComponent(names[0])
            guard let info = try? fm.attributesOfItem(atPath: file.path),
                  info[.type] as? FileAttributeType == .typeRegular else { return nil }
            return file
        }
    }

    /// The name a file goes by from now on: what the other app calls it, or its own, with an ending that says what it is.
    static func name(_ own: String, suggested: String?, type: String?) -> String {
        func ending(_ name: String) -> String {
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
            return name[name.index(after: dot)...].lowercased()
        }
        func fits(_ ending: String) -> Bool {
            !ending.isEmpty && ending != "tmp" && ending.count < 24 && ending.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        }
        let given = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let whole = given.isEmpty ? own : given
        let end = [ending(own), ending(whole), type?.lowercased() ?? ""].first(where: fits) ?? ""
        // A date in a name has dots of its own: only the ending that is put back is taken off.
        let last = ending(whole)
        var stem = !last.isEmpty && (last == end || last == "tmp") ? String(whole.dropLast(last.count + 1)) : whole
        let bad = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        stem = stem.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while stem.utf8.count > 200 { stem.removeLast() }
        if stem.isEmpty { stem = Labels.pick("附件", english: "Attachment") }
        return end.isEmpty ? stem : stem + "." + end
    }
}
