import Foundation
import Synchronization
import Testing
@testable import TeleplyModel

struct MediaInboxTests {
    private let place = temporaryFolder()

    private func inbox(_ now: @escaping @Sendable () -> Date = { Date() }) throws -> MediaInbox {
        try MediaInbox(container: place.appendingPathComponent("group"), now: now)
    }

    private func file(_ name: String, _ text: String = "sound") throws -> URL {
        let folder = place.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// On a Mac the temporary folder lies behind a link, as the shared one does on a phone.
    @Test func severalRecordingsGoInAndComeOutTogether() throws {
        let inbox = try inbox()
        let id = try inbox.begin()
        #expect(inbox.next() == nil)
        for (index, name) in ["新录音 12.m4a", "会议.m4a", "Interview.m4a"].enumerated() {
            let source = try file(name, name)
            let copy = try inbox.copy(source, to: id, at: index)
            // The other app takes its own away.
            try FileManager.default.removeItem(at: source)
            #expect(try String(contentsOf: copy, encoding: .utf8) == name)
        }
        // The app sees nothing before all of it is there.
        #expect(inbox.next() == nil)
        inbox.remove(at: 1, from: id)
        try inbox.finish(id, words: "写个纪要")
        let batch = try #require(inbox.next())
        #expect(batch.id == id && batch.words == "写个纪要")
        #expect(batch.files.map(\.lastPathComponent) == ["新录音 12.m4a", "Interview.m4a"])
        #expect(try batch.files.map { try String(contentsOf: $0, encoding: .utf8) } == ["新录音 12.m4a", "Interview.m4a"])
        // Another process looks at the same folder.
        #expect(try self.inbox().next() == batch)
        try inbox.finish(id, words: "改了")
        #expect(inbox.next()?.words == "改了")
        inbox.discard(id)
        #expect(inbox.next() == nil)
        #expect(throws: MediaInbox.Failure.empty) { try inbox.finish(id) }
    }

    /// Some apps hand out where a recording lies in its place, plainly or in the system's own writing.
    @Test func anAddressIsNoRecording() throws {
        let line = "file:///private/var/mobile/Containers/Shared/AppGroup/1/Recordings/%E4%BC%9A%E8%AE%AE%201.m4a"
        #expect(MediaInbox.isAddress(try file("a.m4a", line)))
        let list = try file("b.m4a")
        try PropertyListSerialization.data(fromPropertyList: [line, "", [String: String]()] as [Any], format: .binary, options: 0).write(to: list)
        #expect(MediaInbox.isAddress(list))
        try PropertyListSerialization.data(fromPropertyList: ["sound", "\(line.count)"], format: .binary, options: 0).write(to: list)
        #expect(!MediaInbox.isAddress(list))
        #expect(!MediaInbox.isAddress(try file("c.m4a")))
        #expect(!MediaInbox.isAddress(try file("d.m4a", "ftypM4A " + line)))
        #expect(!MediaInbox.isAddress(try file("e.m4a", line + String(repeating: " ", count: 4096))))
        #expect(!MediaInbox.isAddress(place.appendingPathComponent("nothing.m4a")))
    }

    @Test func theOldestWaitsInFront() throws {
        let inbox = try inbox()
        var ids: [String] = []
        for name in ["a.m4a", "b.m4a"] {
            let id = try inbox.begin()
            try inbox.copy(try file(name), to: id, at: 0)
            try inbox.finish(id)
            ids.append(id)
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(inbox.next()?.id == ids[0])
        inbox.discard(ids[0])
        #expect(inbox.next()?.files.first?.lastPathComponent == "b.m4a")
    }

    @Test func whatThePageSendsIsNotOffered() throws {
        let later = Mutex<TimeInterval>(0)
        let inbox = try inbox { Date(timeIntervalSinceNow: later.withLock { $0 }) }
        let id = try inbox.begin()
        try inbox.copy(try file("a.m4a"), to: id, at: 0)
        inbox.hold(id)
        #expect(!inbox.sending)
        try inbox.finish(id, words: "写个纪要")
        #expect(inbox.sending && inbox.has(id) && inbox.next() == nil)
        inbox.release(id)
        #expect(!inbox.sending && inbox.next()?.id == id && inbox.next(except: [id]) == nil)
        // Nobody says so any more: the page was ended.
        inbox.hold(id)
        later.withLock { $0 = MediaInbox.beatLife + 5 }
        #expect(!inbox.sending && inbox.next()?.words == "写个纪要")
        inbox.discard(id)
        #expect(!inbox.has(id))
        // It is not there any more, and saying so does not bring it back.
        inbox.hold(id)
        #expect(!inbox.has(id) && !inbox.sending)
    }

    @Test func aPartOfThemIsTaken() throws {
        let inbox = try inbox()
        let id = try inbox.begin()
        for index in 0..<3 { try inbox.copy(try file("\(index).jpg"), to: id, at: index) }
        try inbox.finish(id, words: "哪张好")
        let batch = try #require(inbox.next())
        try inbox.finish(id)
        inbox.take(Array(batch.files.prefix(2)), from: id)
        #expect(inbox.next()?.files.map(\.lastPathComponent) == ["2.jpg"] && inbox.next()?.words == "")
        inbox.take([batch.files[2]], from: id)
        #expect(inbox.next() == nil && !inbox.has(id))
    }

    @Test func whatCannotGoAlongSaysWhy() throws {
        let inbox = try inbox()
        let id = try inbox.begin()
        #expect(throws: MediaInbox.Failure.empty) { try inbox.copy(try file("a.m4a", ""), to: id, at: 0) }
        #expect(throws: MediaInbox.Failure.unreadable) { try inbox.copy(place, to: id, at: 0) }
        #expect(throws: CocoaError.self) { try inbox.copy(place.appendingPathComponent("gone.m4a"), to: id, at: 0) }
        #expect(throws: MediaInbox.Failure.unreadable) { try inbox.copy(try file("a.m4a"), to: "../elsewhere", at: 0) }
        #expect(throws: MediaInbox.Failure.tooMany) { try inbox.copy(try file("a.m4a"), to: id, at: MediaInbox.fileLimit) }
        let long = try file("long.m4a")
        let handle = try FileHandle(forWritingTo: long)
        try handle.truncate(atOffset: UInt64(RelayClient.fileLimit + 1))
        try handle.close()
        #expect(throws: MediaInbox.Failure.tooLarge) { try inbox.copy(long, to: id, at: 0) }
        #expect(throws: MediaInbox.Failure.empty) { try inbox.finish(id) }
        // A name that leads elsewhere takes nothing away.
        inbox.discard("..")
        #expect(FileManager.default.fileExists(atPath: place.appendingPathComponent("group").path))
    }

    @Test func whatNobodyCameForGoes() throws {
        let later = Mutex<TimeInterval>(0)
        let inbox = try inbox { Date(timeIntervalSinceNow: later.withLock { $0 }) }
        let whole = try inbox.begin(), half = try inbox.begin()
        for id in [whole, half] { try inbox.copy(try file("a.m4a"), to: id, at: 0) }
        try inbox.finish(whole)
        later.withLock { $0 = 2 * 86_400 }
        #expect(inbox.next()?.id == whole)
        #expect(throws: (any Error).self) { try inbox.copy(try file("b.m4a"), to: half, at: 1) }
        later.withLock { $0 = 8 * 86_400 }
        #expect(inbox.next() == nil)
    }

    @Test func filesKeepTheNameTheyAreKnownBy() {
        func name(_ own: String, _ suggested: String? = nil, _ type: String? = nil) -> String {
            MediaInbox.name(own, suggested: suggested, type: type)
        }
        // 语音备忘录 says nothing about the name; the file has it.
        #expect(name("新录音 12.m4a") == "新录音 12.m4a")
        #expect(name("0C8E.m4a", "会议") == "会议.m4a")
        #expect(name("0C8E.m4a", "2026.12.29 会议") == "2026.12.29 会议.m4a")
        #expect(name("0C8E.M4A", "会议.M4A") == "会议.m4a")
        #expect(name("load.tmp", "IMG_0001", "heic") == "IMG_0001.heic")
        #expect(name("load.tmp") == "load")
        #expect(name("a.pdf", "x/y:z") == "x-y-z.pdf")
        #expect(name("a.pdf", " . ") == Labels.pick("附件", english: "Attachment") + ".pdf")
        #expect(name("README") == "README")
        let long = name("a.m4a", String(repeating: "长", count: 300))
        #expect(long.utf8.count < 210 && long.hasSuffix(".m4a"))
    }
}
