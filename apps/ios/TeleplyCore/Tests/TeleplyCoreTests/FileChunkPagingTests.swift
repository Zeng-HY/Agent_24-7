import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private struct PagingTransport: RelayTransport {
    let demo = DemoTransport()
    let log = RequestLog()
    var first: RelayResponse?
    var next: RelayResponse?
    var gate: HistoryGate?

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.url.path.hasSuffix("/api/file/text") {
            await log.add(request)
            if queryValue(request, "offset") != nil {
                await gate?.wait()
                if let next { return next }
            } else if let first { return first }
        }
        return try await demo.send(request)
    }
}

@MainActor
struct FileChunkPagingTests {
    private func open(_ transport: any RelayTransport) async -> WorkspaceModel {
        let workspace = WorkspaceModel(store: LocalStore(folder: temporaryFolder()))
        let key = ChatKey(scope: "scope-1", device: DemoData.computerA, app: "codex", chat: "demo")
        workspace.bind(key, client: RelayClient(origin: .default, transport: transport),
                       clientGeneration: 0, synthetic: true)
        await workspace.settle()
        workspace.file(DemoData.chunkedFile)
        await workspace.settle()
        return workspace
    }

    @Test func textChunkBarStateCoversEveryState() {
        func state(_ next: Int64? = 2_097_152, paged: Bool = true, loading: Bool = false,
                   invalid: Bool = false, error: String? = nil) -> TextChunkBarState {
            textChunkBarState(everPaged: paged, nextOffset: next, totalSize: 6_291_456,
                              loading: loading, error: error, invalidOffset: invalid)
        }
        #expect(state(paged: false) == .hidden)
        #expect(state(loading: true) == .loading)
        #expect(state(invalid: true) == .invalidOffset)
        #expect(state(error: "failed") == .error("failed"))
        #expect(state(fileChunkLimitBytes) == .capReached)
        #expect(state() == .more(loadedMB: "2.0", totalMB: "6.0"))
        #expect(state(nil) == .complete)
        #expect(textChunkLineCount("one\r\n\r\n", reported: 0) == 2)
        #expect(textChunkLineCount("", reported: 0) == 0)
    }

    @Test func codePageURLAndChunkIndexRules() throws {
        func address(_ paged: Bool) -> String {
            codePageURLString(dark: false, lang: "text", line: 0, truncated: true,
                              shownBytes: 10, totalBytes: 20, paged: paged)
        }
        #expect(address(true).contains("paged=1"))
        #expect(!address(true).contains("truncated=1"))
        #expect(address(false).contains("truncated=1"))
        #expect(!address(false).contains("paged=1"))
        let base = "\(viewerScheme)://\(viewerHost)/chunk?n="
        let valid = try #require(URL(string: base + "1"))
        #expect(viewerChunkIndex(valid) == 1)
        for invalid in [base + "0", base + "x", "\(viewerScheme)://other/chunk?n=1", "https://\(viewerHost)/chunk?n=1"] {
            let url = try #require(URL(string: invalid))
            #expect(viewerChunkIndex(url) == nil)
        }
    }

    @Test func loadsThreeChunkDemoFileToCompletion() async {
        let workspace = await open(DemoTransport())
        #expect(workspace.fileTextPaged)
        #expect(workspace.fileTextNextOffset == 2_097_152)
        #expect(workspace.fileTextLines == 3)
        #expect(workspace.fileTextBarState == .more(loadedMB: "2.0", totalMB: "6.0"))
        for _ in 0..<2 {
            workspace.loadNextFileChunk()
            await workspace.settleFileChunks()
        }
        #expect(workspace.fileTextChunks.map(\.startLine) == [4, 7])
        #expect(workspace.fileTextLines == 8)
        #expect(workspace.fileTextNextOffset == nil)
        #expect(workspace.fileTextBarState == .complete)
    }

    @Test func oldComputerWithoutNextOffsetHidesBar() async {
        let workspace = await open(PagingTransport(first: .json(#"{"text":"prefix","truncated":true}"#)))
        #expect(workspace.fileTextTruncated)
        #expect(!workspace.fileTextPaged)
        #expect(workspace.fileTextBarState == .hidden)
    }

    @Test func invalidOffset400SetsInvalidOffsetAndReloadResets() async {
        let workspace = await open(PagingTransport(next: .json("{}", status: 400)))
        let session = workspace.fileTextSession
        workspace.loadNextFileChunk()
        await workspace.settleFileChunks()
        #expect(workspace.fileTextBarState == .invalidOffset)
        workspace.reloadCurrentFile()
        await workspace.settle()
        #expect(workspace.fileTextSession == session + 1)
        #expect(workspace.fileTextChunks.isEmpty)
        #expect(workspace.fileTextBarState == .more(loadedMB: "2.0", totalMB: "6.0"))
    }

    @Test func stopsAtTenMegabyteCap() async {
        let transport = PagingTransport(first: .json(#"{"next_offset":10485760,"total_size":20971520}"#))
        let workspace = await open(transport)
        #expect(workspace.fileTextBarState == .capReached)
        workspace.loadNextFileChunk()
        await workspace.settleFileChunks()
        #expect(await transport.log.items.count == 1)
    }

    @Test func concurrentClickIgnoredAndLeavingFileDropsLateChunk() async throws {
        let gate = HistoryGate()
        let transport = PagingTransport(gate: gate)
        let workspace = await open(transport)
        workspace.loadNextFileChunk()
        let task = try #require(workspace.fileChunkTask)
        for _ in 0..<100 {
            if await transport.log.items.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await transport.log.items.count == 2)
        #expect(workspace.fileTextBarState == .loading)
        workspace.loadNextFileChunk()
        workspace.close()
        await gate.release()
        await task.value
        #expect(await transport.log.items.count == 2)
        #expect(workspace.fileTextChunks.isEmpty)
        #expect(workspace.fileTextLines == 0)
        #expect(workspace.fileTextBarState == .hidden)
    }
}
