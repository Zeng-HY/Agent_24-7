import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState

/// A DeepSeek computer that turns a picture send away with the shared `image_unsupported` 400 payload.
private final class ImageRefusalComputer: RelayStreamingTransport, @unchecked Sendable {
    static let refusal = #"{"error":"DeepSeek-V4-Pro 看不了图片：换成 DeepSeek-V4.1-Flash 再发，或者去掉图片","not_submitted":true,"code":"image_unsupported","model":"deepseek-v4-pro","image_models":[{"provider":"deepseek-account","model":"deepseek-flash","name":"DeepSeek-V4.1-Flash"}]}"#

    private let streams = Mutexed<[AsyncThrowingStream<[UInt8], any Error>.Continuation]>([])

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let path = request.url.path
        if path.hasSuffix("/state") {
            return .json(#"{"available":true,"running":false,"active_turn_id":"","queue_available":true,"settings":{"model":"deepseek-v4-pro"}}"#)
        }
        if path.hasSuffix("/send") {
            return .json(Self.refusal, status: 400)
        }
        return RelayResponse(status: 404)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        let (chunks, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        streams.withLock { $0.append(continuation) }
        return RelayStream(status: 200, chunks: chunks)
    }
}

struct SendingSecondsTests {
    @Test func computesWholeElapsedSecondsAndClampsNegativeToZero() {
        #expect(sendingSeconds(createdMs: 1_000, now: Date(timeIntervalSince1970: 3.5)) == 2)
        #expect(sendingSeconds(createdMs: 5_000, now: Date(timeIntervalSince1970: 2.0)) == 0)
    }
}

struct ServiceFailureImageModelsTests {
    @Test func parsesImageModelsWhenRefusedAndDefaultsToNullOtherwise() {
        let failure = ServiceFailure(status: 400, body: Data(ImageRefusalComputer.refusal.utf8))
        #expect(failure.code == "image_unsupported")
        #expect(failure.notSubmitted)
        #expect(failure.imageModels.array.count == 1)
        #expect(failure.imageModels.array[0]["name"].string() == "DeepSeek-V4.1-Flash")

        let plain = ServiceFailure(status: 400, body: Data(#"{"error":"参数无效"}"#.utf8))
        #expect(plain.imageModels == .null)
    }
}

@MainActor
struct SendUXStateTests {
    let device = String(repeating: "a", count: 32)

    func until(_ done: @MainActor () -> Bool) async {
        for _ in 0..<2_000 {
            if done() { return }
            await Task.yield()
        }
    }

    @Test func refusedPicturesKeepTheirCodeAndModels() async {
        let key = ChatKey(scope: "account", device: device, app: "deepseek", chat: "ds-chat")
        let computer = ImageRefusalComputer()
        let model = ChatModel(pacer: IdlePacer(), store: LocalStore(folder: temporaryFolder()),
                              newID: { "request-img-1" }, now: { 1_000 })
        model.bind(key, client: RelayClient(origin: .default, transport: computer),
                   clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        await until { model.ready && model.control.available }
        model.edit("看下这张图")
        model.send()
        await model.settleSends()
        let kept = model.submissions.first
        #expect(kept?.label == "未接收")
        let notes = jsonValue(kept?.body ?? "{}")
        #expect(notes[SendNote.sendCode].string() == "image_unsupported")
        #expect(notes[SendNote.imageModels].array.count == 1)
        #expect(notes[SendNote.imageModels].array[0]["name"].string() == "DeepSeek-V4.1-Flash")
    }

    @Test func deepSeekListsAreReadOncePerDay() async {
        let key = ChatKey(scope: "account", device: device, app: "deepseek", chat: "ds-chat")
        let transport = RecordingTransport { request in
            if request.url.path.hasSuffix("/api/deepseek/models") {
                return .json(#"{"groups":[{"id":"deepseek-account","name":"DeepSeek","models":[{"id":"deepseek-v4-pro","name":"DeepSeek-V4-Pro","images":false},{"id":"deepseek-flash","name":"DeepSeek-V4.1-Flash","images":true}]}]}"#)
            }
            if request.url.path.hasSuffix("/api/deepseek/permissions") {
                return .json(#"{"options":[{"value":"default","name":"默认"}]}"#)
            }
            return RelayResponse(status: 404)
        }
        let workspace = WorkspaceModel(store: LocalStore(folder: temporaryFolder()))
        workspace.bind(key, client: RelayClient(origin: .default, transport: transport),
                       clientGeneration: 0, synthetic: false)
        await workspace.settle()

        workspace.loadChoices()
        await workspace.settle()
        workspace.loadChoices()
        await workspace.settle()

        let afterTwo = await transport.log.items
        #expect(afterTwo.filter { $0.url.path.hasSuffix("/api/deepseek/models") }.count == 1)
        #expect(afterTwo.filter { $0.url.path.hasSuffix("/api/deepseek/permissions") }.count == 1)

        workspace.loadChoices(fresh: true)
        await workspace.settle()

        let afterRefresh = await transport.log.items
        #expect(afterRefresh.filter { $0.url.path.hasSuffix("/api/deepseek/models") }.count == 2)
        #expect(afterRefresh.filter { $0.url.path.hasSuffix("/api/deepseek/permissions") }.count == 2)
    }
}
