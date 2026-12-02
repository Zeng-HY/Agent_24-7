import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

private enum PoolTrace: Equatable, Sendable {
    case flush(ConnectionPool, FlushCause)
    case path(String)
    case open(Int)

    var isListRead: Bool {
        if case .path(let path) = self { return path.hasSuffix("/api/chats") }
        return false
    }

    var isFlush: Bool {
        if case .flush = self { return true }
        return false
    }
}

private final class FreshBase: RelayStreamingTransport, RelayConnectionFlushing {
    let trace = Mutexed<[PoolTrace]>([])
    private let opens = Mutexed(0)
    let answer: @Sendable (RelayRequest) async throws -> RelayResponse
    let open: @Sendable (Int) async throws -> RelayStream

    init(answer: @escaping @Sendable (RelayRequest) async throws -> RelayResponse = { _ in RelayResponse(status: 200) },
         open: @escaping @Sendable (Int) async throws -> RelayStream = { _ in throw URLError(.unsupportedURL) }) {
        self.answer = answer
        self.open = open
    }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        trace.withLock { $0.append(.path(request.url.path)) }
        return try await answer(request)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        let count = opens.withLock { value in
            value += 1
            return value
        }
        trace.withLock { $0.append(.open(count)) }
        return try await open(count)
    }

    func flushConnections(_ pool: ConnectionPool, because cause: FlushCause) {
        trace.withLock { $0.append(.flush(pool, cause)) }
    }

    var flushes: [PoolTrace] {
        trace.withLock { $0.filter(\.isFlush) }
    }
}

private final class PoolClock: Sendable {
    private let time = Mutexed(ContinuousClock.now)
    func now() -> ContinuousClock.Instant { time.withLock { $0 } }
    func advance(_ seconds: Int) { time.withLock { $0 += .seconds(seconds) } }
}

private func eventuallyConnected(_ ready: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(2)
    while !ready(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    return ready()
}

struct FreshConnectionsTests {
    private var request: RelayRequest {
        RelayRequest(method: .get, url: URL(string: "https://example.invalid/api/chats")!, headers: [:], deadline: 40)
    }

    @Test func failureClassificationAndCodes() {
        let codes: [URLError.Code] = [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                                      .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff,
                                      .callIsActive, .dataNotAllowed]
        for code in codes {
            #expect(mayBeDeadConnection(URLError(code)))
            #expect(mayBeDeadConnection(NSError(domain: NSURLErrorDomain, code: code.rawValue)))
        }
        #if canImport(Darwin)
        let posix: [POSIXErrorCode] = [.ENETDOWN, .ENETUNREACH, .ENETRESET, .ECONNABORTED, .ECONNRESET,
                                        .ENOTCONN, .ETIMEDOUT, .EHOSTDOWN, .EHOSTUNREACH, .EPIPE]
        for code in posix {
            #expect(mayBeDeadConnection(NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue))))
        }
        #expect(failureCode(POSIXError(.ECONNABORTED)) == "POSIX 53")
        #endif
        for code in [URLError.Code.cancelled, .badServerResponse, .cannotParseResponse] {
            #expect(!mayBeDeadConnection(URLError(code)))
            #expect(!mayBeDeadConnection(NSError(domain: NSURLErrorDomain, code: code.rawValue)))
        }
        let errors: [any Error] = [ServiceFailure(status: 502), ReadFailure("test"), RelayError.unreadable]
        for error in errors {
            #expect(!mayBeDeadConnection(error))
            #expect(failureCode(error) == nil)
        }
        #expect(!mayBeDeadConnection(CancellationError()))
        #expect(failureCode(CancellationError()) == "cancelled")
        #expect(failureCode(URLError(.timedOut)) == "URLError -1001")
        #expect(failureCode(URLError(.networkConnectionLost)) == "URLError -1005")
    }

    @Test func oneTimeoutRetiresOnlyTheRequestPool() async {
        let base = FreshBase(answer: { _ in throw URLError(.timedOut) })
        do {
            _ = try await FreshConnections(base: base, pools: base).send(request)
            Issue.record("Expected a timeout")
        } catch {
            #expect((error as? URLError)?.code == .timedOut)
            #expect(base.flushes == [.flush(.requests, .failure("URLError -1001"))])
        }
    }

    @Test func concurrentTimeoutsRetireOnePoolAndPreserveTheError() async {
        let gate = Gate()
        let clock = PoolClock()
        let base = FreshBase(answer: { _ in await gate.wait(); throw URLError(.timedOut) })
        let fresh = FreshConnections(base: base, pools: base, now: clock.now)
        let call = request
        let send: @Sendable () async -> URLError.Code? = {
            do { _ = try await fresh.send(call); return nil }
            catch { return (error as? URLError)?.code }
        }
        async let first = send()
        async let second = send()
        let both = await eventuallyConnected { base.trace.withLock { $0.count == 2 } }
        #expect(both)
        clock.advance(30)
        await gate.open()
        let firstCode = await first
        let secondCode = await second
        #expect(firstCode == .timedOut)
        #expect(secondCode == .timedOut)
        #expect(base.flushes == [.flush(.requests, .failure("URLError -1001"))])
    }

    @Test func offlineFailuresAreSpaced() async {
        let clock = PoolClock()
        let base = FreshBase(answer: { _ in throw URLError(.notConnectedToInternet) })
        let fresh = FreshConnections(base: base, pools: base, now: clock.now)
        let flush = PoolTrace.flush(.requests, .failure("URLError -1009"))
        _ = try? await fresh.send(request)
        clock.advance(1)
        _ = try? await fresh.send(request)
        #expect(base.flushes == [flush])
        clock.advance(30)
        _ = try? await fresh.send(request)
        #expect(base.flushes == [flush, flush])
    }

    @Test func requestFromBeforeForegroundCannotFlushAgain() async {
        let gate = Gate()
        let clock = PoolClock()
        let base = FreshBase(answer: { _ in await gate.wait(); throw URLError(.timedOut) })
        let fresh = FreshConnections(base: base, pools: base, now: clock.now)
        let call = request
        let pending = Task { try await fresh.send(call) }
        let started = await eventuallyConnected { base.trace.withLock { !$0.isEmpty } }
        #expect(started)
        clock.advance(1)
        fresh.flushConnections(.requests, because: .foreground)
        fresh.flushConnections(.stream, because: .foreground)
        fresh.flushConnections(.files, because: .foreground)
        clock.advance(30)
        await gate.open()
        _ = await pending.result
        #expect(base.flushes == [.flush(.requests, .foreground), .flush(.stream, .foreground), .flush(.files, .foreground)])
    }

    @Test func answersCancellationAndUploadsKeepThePool() async throws {
        for status in [200, 502] {
            let base = FreshBase(answer: { _ in RelayResponse(status: status) })
            let answer = try await FreshConnections(base: base, pools: base).send(request)
            #expect(answer.status == status)
            #expect(base.flushes.isEmpty)
        }
        let errors: [any Error] = [CancellationError(), URLError(.cancelled), URLError(.timedOut)]
        for error in errors {
            var call = request
            if (error as? URLError)?.code == .timedOut { call.upload = URL(fileURLWithPath: "/upload") }
            let base = FreshBase(answer: { _ in throw error })
            do {
                _ = try await FreshConnections(base: base, pools: base).send(call)
                Issue.record("Expected send to fail")
            } catch let caught {
                #expect(failureCode(caught) == failureCode(error))
            }
            #expect(base.flushes.isEmpty)
        }
    }

    @Test func streamFailureRetiresPoolBeforeReachingReader() async throws {
        for failsOpening in [true, false] {
            let base = FreshBase(open: { _ in
                if failsOpening { throw URLError(.timedOut) }
                return RelayStream(status: 202, chunks: AsyncThrowingStream {
                    $0.yield([42])
                    $0.finish(throwing: URLError(.timedOut))
                })
            })
            var received: [[UInt8]] = []
            do {
                let stream = try await FreshConnections(base: base, pools: base).stream(request)
                #expect(stream.status == 202)
                for try await chunk in stream.chunks { received.append(chunk) }
                Issue.record("Expected stream to fail")
            } catch {
                #expect((error as? URLError)?.code == .timedOut)
                #expect(base.flushes == [.flush(.stream, .failure("URLError -1001"))])
            }
            #expect(received == (failsOpening ? [] : [[42]]))
        }
    }

    @Test func finishedAndCancelledStreamsKeepTheirPool() async throws {
        for cancel in [false, true] {
            let stopped = Mutexed(false)
            let (chunks, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
            continuation.onTermination = { reason in
                if case .cancelled = reason { stopped.withLock { $0 = true } }
            }
            let base = FreshBase(open: { _ in RelayStream(status: 200, chunks: chunks) })
            let stream = try await FreshConnections(base: base, pools: base).stream(request)
            let reader = Task { for try await _ in stream.chunks {} }
            if cancel { reader.cancel() } else { continuation.finish() }
            _ = await reader.result
            if cancel {
                let cancelled = await eventuallyConnected { stopped.withLock { $0 } }
                #expect(cancelled)
            }
            #expect(base.flushes.isEmpty)
        }
    }

    @MainActor @Test func conversationFlushesBeforeReconnecting() async {
        let (chunks, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        let base = FreshBase(answer: { call in
            guard call.url.path.hasSuffix("/state") else { return RelayResponse(status: 404) }
            return .json(#"{"available":true,"running":false,"queue_available":true}"#)
        }, open: { attempt in
            if attempt == 1 { throw URLError(.timedOut) }
            return RelayStream(status: 200, chunks: chunks)
        })
        let client = RelayClient(origin: .default, transport: FreshConnections(base: base, pools: base))
        let model = ChatModel(pacer: CountingPacer(free: 1), store: LocalStore(folder: temporaryFolder()))
        let key = ChatKey(scope: "test", device: String(repeating: "a", count: 32), app: "codex", chat: "chat")
        model.bind(key, client: client, clientGeneration: 0, active: true, synthetic: false) { _, _ in }
        defer {
            model.bind(nil, client: client, clientGeneration: 0, active: false, synthetic: false) { _, _ in }
            continuation.finish()
        }
        let reopened = await eventuallyConnected { base.trace.withLock { $0.contains(.open(2)) } }
        #expect(reopened)
        let events = base.trace.withLock { $0.filter { if case .path = $0 { return false }; return true } }
        #expect(events == [.open(1), .flush(.stream, .failure("URLError -1001")), .open(2)])
    }
}

extension AppModelTests {
    @Test func foregroundFlushesAllPoolsBeforeTheListRead() async {
        let demo = DemoTransport()
        let base = FreshBase(answer: { try await demo.send($0) })
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: base, demo: { DemoTransport() }, pacer: IdlePacer()))
        await signedInOnA(model)
        model.setForeground(true)
        #expect(base.flushes.isEmpty)
        model.setForeground(false)
        #expect(base.flushes.isEmpty)
        base.trace.withLock { $0.removeAll() }
        model.setForeground(true)
        let listed = await eventuallyConnected {
            base.trace.withLock { $0.contains(where: \.isListRead) }
        }
        #expect(listed)
        let expected: [PoolTrace] = [.flush(.requests, .foreground), .flush(.stream, .foreground), .flush(.files, .foreground)]
        #expect(base.flushes == expected)
        let beforeList = base.trace.withLock { $0.prefix { !$0.isListRead }.filter(\.isFlush) }
        #expect(beforeList == expected)
        model.setForeground(false)
    }

    @Test func foregroundRenewalRunsOncePerReturn() async {
        let demo = DemoTransport()
        let base = FreshBase(answer: { try await demo.send($0) })
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: base, demo: { DemoTransport() }, pacer: IdlePacer()))
        await signedInOnA(model)
        let expected: [PoolTrace] = [.flush(.requests, .foreground), .flush(.stream, .foreground), .flush(.files, .foreground)]
        model.willComeToFront()
        #expect(base.flushes.isEmpty)
        model.setForeground(false)
        #expect(base.flushes.isEmpty)
        model.willComeToFront()
        #expect(base.flushes == expected)
        model.setForeground(true)
        #expect(base.flushes == expected)
        model.setForeground(false)
        model.setForeground(true)
        #expect(base.flushes == expected + expected)
        model.setForeground(false)
    }

    @Test func foregroundRenewalPrecedesNotificationRequests() async throws {
        let demo = DemoTransport()
        let base = FreshBase(answer: { try await demo.send($0) })
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: base, demo: { DemoTransport() }, pacer: IdlePacer()))
        await signedInOnA(model)
        let target = try #require(PushTarget(device: DemoData.computerA, app: "codex", chat: "demo"))
        model.setForeground(false)
        base.trace.withLock { $0.removeAll() }
        model.willComeToFront()
        model.openNotification(target)
        await model.settle()
        let trace = base.trace.withLock { $0 }
        let expected: [PoolTrace] = [.flush(.requests, .foreground), .flush(.stream, .foreground), .flush(.files, .foreground)]
        let accountRead = try #require(trace.firstIndex { event in
            guard case .path(let path) = event else { return false }
            return path.hasSuffix("/account/state")
        })
        #expect(trace[..<accountRead].filter(\.isFlush) == expected)
        #expect(model.chat?.id == target.chat)
    }
}
