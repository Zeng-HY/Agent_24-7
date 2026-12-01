// 12-01: After sleep or a network change a pooled connection can stop answering.
// Retire it before the next request or stream reconnects. Failures from the same
// batch need only one flush, and a request already sent is never replayed here.
import Foundation
import Synchronization
#if canImport(Darwin)
import Darwin
#endif

/// The independent sessions for ordinary requests, live streams and file transfers.
public enum ConnectionPool: String, Sendable, CaseIterable { case requests, stream, files }
/// Records why a transport was asked to retire pooled connections.
public enum FlushCause: Sendable, Equatable { case foreground, failure(String) }

/// Lets callers retire connections in one session independently of the others.
public protocol RelayConnectionFlushing: Sendable {
    /// Retires pooled connections so later calls can establish fresh ones.
    func flushConnections(_ pool: ConnectionPool, because cause: FlushCause)
}

/// Identifies network failures that can leave a pooled connection unusable.
public func mayBeDeadConnection(_ error: any Error) -> Bool {
    guard !(error is CancellationError) else { return false }
    let ns = error as NSError
    switch ns.domain {
    case NSURLErrorDomain:
        switch URLError.Code(rawValue: ns.code) {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed: return true
        default: return false
        }
    #if canImport(Darwin)
    case NSPOSIXErrorDomain:
        guard let code = Int32(exactly: ns.code) else { return false }
        switch POSIXErrorCode(rawValue: code) {
        case .ENETDOWN, .ENETUNREACH, .ENETRESET, .ECONNABORTED, .ECONNRESET, .ENOTCONN,
             .ETIMEDOUT, .EHOSTDOWN, .EHOSTUNREACH, .EPIPE: return true
        default: return false
        }
    #endif
    default: return false
    }
}

/// Returns a short diagnostic code for cancellation or a recognized network error.
public func failureCode(_ error: any Error) -> String? {
    if error is CancellationError { return "cancelled" }
    let ns = error as NSError
    switch ns.domain {
    case NSURLErrorDomain: return "URLError \(ns.code)"
    case NSPOSIXErrorDomain: return "POSIX \(ns.code)"
    default: return nil
    }
}

/// Retires stale request and stream connections after a failure so the next call can reconnect.
public final class FreshConnections: RelayStreamingTransport, RelayFileTransport, RelayConnectionFlushing {
    private let base: any RelayStreamingTransport
    private let pools: any RelayConnectionFlushing
    private let spacing: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let last = Mutex<[ConnectionPool: ContinuousClock.Instant]>([:])

    /// Wraps the transport and uses the supplied clock to space failure-triggered flushes.
    public init(base: any RelayStreamingTransport, pools: any RelayConnectionFlushing, spacing: Duration = .seconds(5),
                now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.base = base
        self.pools = pools
        self.spacing = spacing
        self.now = now
    }

    /// Flushes immediately and records the time so older failures cannot trigger another flush.
    public func flushConnections(_ pool: ConnectionPool, because cause: FlushCause) {
        last.withLock { $0[pool] = now() }
        pools.flushConnections(pool, because: cause)
    }

    private func failed(_ pool: ConnectionPool, started: ContinuousClock.Instant, error: any Error) {
        guard mayBeDeadConnection(error) else { return }
        let flush = last.withLock { times in
            let instant = now()
            if let previous = times[pool], started < previous || instant - previous < spacing { return false }
            times[pool] = instant
            return true
        }
        if flush { pools.flushConnections(pool, because: .failure(failureCode(error) ?? "")) }
    }

    /// Sends once and checks ordinary request failures for a stale connection. Uploads pass through.
    public func send(_ request: RelayRequest) async throws -> RelayResponse {
        if request.upload != nil { return try await base.send(request) }
        let started = now()
        do { return try await base.send(request) } catch {
            failed(.requests, started: started, error: error)
            throw error
        }
    }

    /// Forwards the file download and its progress to the underlying transport.
    public func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> RelayDownload {
        guard let files = base as? any RelayFileTransport else { throw ReadFailure("当前服务不支持下载文件") }
        return try await files.download(request, limit: limit, progress: progress)
    }

    /// Watches for connection failures both when opening the stream and while reading its chunks.
    public func stream(_ request: RelayRequest) async throws -> RelayStream {
        let started = now()
        let opened: RelayStream
        do { opened = try await base.stream(request) } catch {
            if !Task.isCancelled { failed(.stream, started: started, error: error) }
            throw error
        }
        let chunks = AsyncThrowingStream<[UInt8], any Error> { continuation in
            let reader = Task {
                do {
                    for try await chunk in opened.chunks { continuation.yield(chunk) }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled { self.failed(.stream, started: started, error: error) }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        return RelayStream(status: opened.status, chunks: chunks)
    }
}
