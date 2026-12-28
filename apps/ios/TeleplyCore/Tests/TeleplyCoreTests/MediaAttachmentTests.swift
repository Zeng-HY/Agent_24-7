import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState

@MainActor
struct MediaAttachmentTests {
    let helper = AttachmentTests()

    @Test func acceptedAudioAndVideoUseOrdinaryFilesAndOnlySendWhenAsked() async throws {
        let watched = WatchedTransport()
        let model = await helper.demoConversation("原生阅读示例", on: watched)
        let w = model.workspace
        let key = try #require(w.key)
        let files = try [helper.staged("meeting.m4a", size: 71), helper.staged("demo.MOV", size: 89)]
        try await model.importLocalAttachments(files, for: key)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        for url in files { try FileManager.default.removeItem(at: url) }
        await w.settle()
        let requests = await watched.log.items.filter { $0.upload != nil }
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.url.path.hasSuffix("/api/files/upload") && queryValue($0, "id") == key.chat })
        let extras = try w.sendExtras()
        #expect(extras["attachments"].array.isEmpty)
        #expect(extras["references"].array.map { $0["name"].string() } == ["meeting.m4a", "demo.MOV"])
        #expect(extras["references"].array.map { $0["size"].int() } == [71, 89])
        #expect(model.conversation.submissions.isEmpty)
        model.conversation.edit("Check these")
        model.conversation.send()
        await model.conversation.settle()
        await w.settle()
        let body = jsonValue(try #require(model.conversation.submissions.first).body)
        #expect(body["references"] == extras["references"])
        #expect(w.saved["uploads"].array.isEmpty)
    }

    @Test func sharedDocumentsAndPhotosKeepTheirFilenamesAndCorrectEndpoints() async throws {
        let watched = WatchedTransport()
        let model = await helper.demoConversation("原生阅读示例", on: watched)
        let w = model.workspace
        let key = try #require(w.key)
        let names = ["One.PDF", "Slide deck.pptx", "图.png", "Sheet.xlsx", "Text.docx", "Box.zip", "Voice.aac"]
        let files = try names.map { try helper.staged($0, size: 19) }
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try png.write(to: files[2])
        try await model.importLocalAttachments(files, for: key)
        await w.settle()
        #expect(w.saved["uploads"].array.map { $0["name"].string() } == names)
        let requests = await watched.log.items.filter { $0.upload != nil }
        #expect(requests.count == files.count)
        for request in requests {
            let image = queryValue(request, "name") == names[2]
            #expect(request.url.path.hasSuffix(image ? "/api/codex/upload" : "/api/files/upload"))
        }
        let extras = try w.sendExtras()
        #expect(extras["attachments"].array.count == 1)
        #expect(extras["references"].array.map { $0["name"].string() } == names.filter { $0 != names[2] })
        #expect(model.conversation.submissions.isEmpty)
    }

    @Test func mixedSelectionKeepsItsOwnerThroughSwitchAndReturn() async throws {
        let model = await helper.demoConversation("原生阅读示例")
        let w = model.workspace
        let owner = try #require(w.key)
        let chat = try #require(model.chat)
        let batch = try model.beginAttachmentImport(for: owner, count: 4)
        #expect(throws: ReadFailure.self) { try w.sendExtras() }
        let files = try ["one.png", "sound.wav", "two.png", "video.mp4"].map {
            AttachmentCopy(file: try helper.staged($0, size: 81), image: $0.hasSuffix(".png"))
        }
        model.back()
        await model.settle()
        await w.settle()
        #expect(w.key != owner)
        try model.finishAttachmentImport(files, for: batch)
        #expect(w.saved["uploads"].array.isEmpty)
        model.open(chat)
        await model.settle()
        await w.settle()
        #expect(w.key == owner)
        #expect(w.saved["uploads"].array.map { $0["name"].string() } == ["one.png", "sound.wav", "two.png", "video.mp4"])
        let extras = try w.sendExtras()
        #expect(extras["attachments"].array.count == 2)
        #expect(extras["references"].array.map { $0["name"].string() } == ["sound.wav", "video.mp4"])
        #expect(!w.importingAttachments)
    }

    @Test func newConversationKeepsTheSameDraftAndFileReferences() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "codex", projectless: true)
        let w = model.workspace
        let key = try #require(w.key)
        let urls = try [helper.staged("Voice Memo.m4a", size: 34), helper.staged("demo.mov", size: 38)]
        try await model.importLocalAttachments(urls, for: key)
        await w.settle()
        let draft = w.saved["new_id"].string()
        #expect(draft.count == 32)
        #expect(model.jobs.jobs.isEmpty)
        w.close()
        await demo.openSheet(model, app: "codex")
        var jobs: [NewJob] = []
        w.created = { jobs.append($0) }
        w.edit("first_message", "Review")
        w.create()
        await w.settle()
        let job = try #require(jobs.first)
        #expect(job.request == draft)
        #expect(job.body["attachments"].array.isEmpty)
        #expect(job.body["references"].array.map { $0["name"].string() } == ["Voice Memo.m4a", "demo.mov"])
    }

    @Test func wrongTargetBadFileAndOverLimitAreAtomic() async throws {
        let model = await helper.demoConversation("原生阅读示例")
        let w = model.workspace
        let owner = try #require(w.key)
        var wrong = owner
        wrong.app = "other"
        let file = try helper.staged("memo.m4a", size: 8)
        await #expect(throws: ReadFailure.self) { try await model.importLocalAttachments([file], for: wrong) }
        await #expect(throws: ReadFailure.self) { try await model.importLocalAttachments([file, file.deletingLastPathComponent()], for: owner) }
        #expect(!w.importingAttachments && w.saved["uploads"].array.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(RelayClient.fileLimit == 64 * 1024 * 1024)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(RelayClient.fileLimit + 1))
        try handle.close()
        await #expect(throws: ReadFailure.self) { try await model.importLocalAttachments([file], for: owner) }
        #expect(!w.importingAttachments && w.saved["uploads"].array.isEmpty)
        w.addReference(["id": "folder", "kind": "folder"])
        w.addReference(["id": "topic", "kind": "chat"])
        #expect(w.remainingAttachments == 19)
        #expect(throws: ReadFailure.self) { try model.beginAttachmentImport(for: owner, count: 20) }
        let batch = try model.beginAttachmentImport(for: owner, count: 19)
        w.abandonImport(batch)
        #expect(!w.importingAttachments)
    }
}
