import Foundation
import Synchronization
import TeleplyModel

/// 诊断记录 (spec 4.6, iOS only): the last requests (method, path, status, time, error; never a body, a query or
/// the sign-in), the app's own lines, and the crash reports the system collected, shared as one text file. The
/// app is built on Windows, where nothing on the iPhone can be seen otherwise.
/// 12-01: Record the protocol and connection reuse for each transaction, including when a stream ends.
nonisolated final class DiagnosticsLog: Sendable {
    static let shared = DiagnosticsLog()
    private let lines = Mutex<[String]>([])

    // DateFormatter formats safely from any thread.
    nonisolated(unsafe) static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    func note(_ text: String) {
        let line = Self.clock.string(from: Date()) + " " + text
        lines.withLock { lines in
            lines.append(line)
            if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        }
    }

    /// Logs the status or error and elapsed time, with connection details when available.
    func request(_ request: RelayRequest, status: Int?, seconds: Double, error: (any Error)?, connection: String?) {
        var outcome = status.map(String.init) ?? "?"
        if let error {
            outcome = "失败：" + describe(error)
            if let code = failureCode(error) { outcome += " " + code }
        }
        record(request, outcome: outcome, seconds: seconds, connection: connection)
    }

    /// Records how an opened stream ended and how long it stayed open.
    func streamEnded(_ request: RelayRequest, outcome: String, seconds: Double, connection: String?) {
        record(request, outcome: outcome, seconds: seconds, connection: connection)
    }

    private func record(_ request: RelayRequest, outcome: String, seconds: Double, connection: String?) {
        // The path only: queries carry search words and conversation ids.
        let duration = String(format: "%.2fs", seconds)
        note([request.method.rawValue, request.url.path, outcome, duration, connection].compactMap { $0 }.joined(separator: " "))
    }

    var recent: [String] { lines.withLock { $0 } }
}

/// Keeps task connection metrics available for diagnostics across delegate callbacks.
nonisolated final class ConnectionReport: @unchecked Sendable {
    private let lock = NSLock()
    private var summary: String?

    func collect(_ metrics: URLSessionTaskMetrics) {
        let transactions = metrics.transactionMetrics.map { transaction in
            (transaction.networkProtocolName ?? "?") + " " + (transaction.isReusedConnection ? "复用" : "新连接")
        }
        lock.withLock { summary = transactions.isEmpty ? "?" : transactions.joined(separator: " → ") }
    }

    func settled() async -> String? {
        let deadline = ContinuousClock.now + .milliseconds(200)
        while ContinuousClock.now < deadline {
            if let value = lock.withLock({ summary }) { return value }
            do { try await ContinuousClock().sleep(until: min(deadline, ContinuousClock.now + .milliseconds(5))) }
            catch { break }
        }
        return lock.withLock { summary }
    }
}

/// The phone's own requests, timed into 诊断记录. Only the real service is logged; the demo is not.
nonisolated struct LoggedTransport: RelayStreamingTransport, RelayFileTransport {
    let base: URLSessionTransport
    let log: DiagnosticsLog

    /// The real service: URLSession with connection recovery and these lines.
    static func service() -> any RelayTransport {
        let sessions = URLSessionTransport(log: .shared)
        return FreshConnections(base: LoggedTransport(base: sessions, log: .shared), pools: sessions)
    }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        let report = ConnectionReport()
        let start = ContinuousClock.now
        do {
            let response = try await base.send(request, report: report)
            let elapsed = Self.seconds(since: start)
            log.request(request, status: response.status, seconds: elapsed, error: nil, connection: await report.settled())
            return response
        } catch {
            let elapsed = Self.seconds(since: start)
            log.request(request, status: nil, seconds: elapsed, error: error, connection: await report.settled())
            throw error
        }
    }

    func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> RelayDownload {
        let report = ConnectionReport()
        let start = ContinuousClock.now
        do {
            let answer = try await base.download(request, limit: limit, progress: progress, report: report)
            let elapsed = Self.seconds(since: start)
            log.request(request, status: answer.status, seconds: elapsed, error: nil, connection: await report.settled())
            return answer
        } catch {
            let elapsed = Self.seconds(since: start)
            log.request(request, status: nil, seconds: elapsed, error: error, connection: await report.settled())
            throw error
        }
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        let report = ConnectionReport()
        let start = ContinuousClock.now
        do {
            let stream = try await base.stream(request, report: report)
            let elapsed = Self.seconds(since: start)
            log.request(request, status: stream.status, seconds: elapsed, error: nil, connection: nil)
            guard (200..<300).contains(stream.status) else { return stream }
            let chunks = AsyncThrowingStream<[UInt8], any Error> { continuation in
                let reader = Task {
                    do {
                        for try await chunk in stream.chunks { continuation.yield(chunk) }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { reason in
                    reader.cancel()
                    let outcome: String
                    switch reason {
                    case .cancelled: outcome = "关闭"
                    case .finished(let error):
                        if let error { outcome = "断开：" + (failureCode(error) ?? describe(error)) }
                        else { outcome = "结束" }
                    @unknown default: outcome = "?"
                    }
                    let duration = Self.seconds(since: start)
                    Task.detached {
                        log.streamEnded(request, outcome: outcome, seconds: duration, connection: await report.settled())
                    }
                }
            }
            return RelayStream(status: stream.status, chunks: chunks)
        } catch {
            let elapsed = Self.seconds(since: start)
            log.request(request, status: nil, seconds: elapsed, error: error, connection: await report.settled())
            throw error
        }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}
