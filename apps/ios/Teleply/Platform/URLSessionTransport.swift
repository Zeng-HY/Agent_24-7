import Foundation
import TeleplyModel

/// URLSession set up like the Android OkHttp client (RelayApi.kt): no cookie jar, no cache, no stored
/// credentials, redirects handed back instead of followed, nothing retried. The sign-in is added by RelayClient
/// from the keychain. The live stream has its own session: 25 s without a byte counts as dropped (the computer
/// sends a heartbeat every 8 s), and it may stay open for a day. Files go up and down on a third: up to an hour
/// in all (11-15: was 15 minutes, too short for 500 MB on a slow line), a minute of silence. An upload goes from its
/// file with its length, never in chunks.
nonisolated final class URLSessionTransport: RelayStreamingTransport, RelayFileTransport, RelayConnectionFlushing {
    private let session: URLSession
    private let streamSession: URLSession
    private let fileSession: URLSession

    private let log: DiagnosticsLog?

    init(log: DiagnosticsLog? = nil) {
        self.log = log
        session = URLSession(configuration: Self.configuration(idle: 30, total: 130), delegate: RedirectRefusal(), delegateQueue: nil)
        streamSession = URLSession(configuration: Self.configuration(idle: 25, total: 86_400), delegate: RedirectRefusal(), delegateQueue: nil)
        fileSession = URLSession(configuration: Self.configuration(idle: 60, total: 3_600), delegate: RedirectRefusal(), delegateQueue: nil)
    }

    /// Flushes the selected session and records the reason in diagnostics.
    func flushConnections(_ pool: ConnectionPool, because cause: FlushCause) {
        let name: String
        switch pool {
        case .requests:
            session.flush {}
            name = "请求"
        case .stream:
            streamSession.flush {}
            name = "实时连接"
        case .files:
            fileSession.flush {}
            name = "文件"
        }
        let reason: String
        switch cause {
        case .foreground: reason = "回到前台"
        case .failure(let code): reason = code.isEmpty ? "失败" : code
        }
        log?.note("换新连接 \(name)：\(reason)")
    }

    static func configuration(idle: TimeInterval, total: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = idle
        configuration.timeoutIntervalForResource = total
        return configuration
    }

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        try await send(request, report: nil)
    }

    /// Collects connection metrics for the request when a report is supplied.
    func send(_ request: RelayRequest, report: ConnectionReport?) async throws -> RelayResponse {
        let urlRequest = Self.urlRequest(request)
        // The whole call has a deadline (Android callTimeout); the session's own timeout only covers silence.
        let upload = request.upload
        let session = upload == nil ? self.session : fileSession
        let watch = report.map { ConnectionWatch(report: $0) }
        return try await withThrowingTaskGroup(of: RelayResponse?.self) { group in
            group.addTask {
                let answer: (Data, URLResponse)
                if let upload {
                    answer = try await session.upload(for: urlRequest, fromFile: upload, delegate: watch)
                } else {
                    answer = try await session.data(for: urlRequest, delegate: watch)
                }
                return Self.response(answer.0, answer.1)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(request.deadline))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let answer = first else { throw URLError(.timedOut) }
            return answer
        }
    }

    /// Downloads to a file of our own (the system deletes its own when the task ends); one bigger than [limit] is
    /// refused rather than kept cut short, and one shorter than its Content-Length too (Android 1.0.2). [progress]
    /// hears the bytes so far four times a second. Cancelling the caller cancels the download.
    func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> RelayDownload {
        try await download(request, limit: limit, progress: progress, report: nil)
    }

    /// Collects connection metrics for the file download when a report is supplied.
    func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?, report: ConnectionReport?) async throws -> RelayDownload {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-file-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appendingPathComponent("download")
        let running = RunningDownload()
        let monitor = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let counts = running.counts else { continue }
                // 11-15: over [limit] by its length or by what came so far, it stops now, not once it all came down
                if counts.total > limit || counts.got > limit {
                    running.refuse()
                    return
                }
                if counts.got > 0 { progress?(counts.got, counts.total) }
            }
        }
        defer { monitor.cancel() }
        let answer: (status: Int, expected: Int64)
        do {
            let urlRequest = Self.urlRequest(request)
            let session = fileSession
            answer = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(status: Int, expected: Int64), any Error>) in
                    let task = session.downloadTask(with: urlRequest) { temporary, response, error in
                        // The system's file goes when this returns, so it is moved now.
                        do {
                            if let error { throw error }
                            guard let temporary, let response else { throw URLError(.badServerResponse) }
                            try FileManager.default.moveItem(at: temporary, to: kept)
                            continuation.resume(returning: (status: (response as? HTTPURLResponse)?.statusCode ?? 0, expected: response.expectedContentLength))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                    if let report { task.delegate = ConnectionWatch(report: report) }
                    running.start(task)
                }
            } onCancel: {
                running.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if running.refused { throw ReadFailure(RelayClient.tooLargeToDownload) }
            throw error
        }
        let status = answer.status
        guard (200..<300).contains(status) else {
            let body = (try? Data(contentsOf: kept)).map { Data($0.prefix(65_536)) } ?? Data()
            try? FileManager.default.removeItem(at: folder)
            return RelayDownload(status: status, body: body)
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: kept.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= limit else {
            try? FileManager.default.removeItem(at: folder)
            throw ReadFailure(RelayClient.tooLargeToDownload)
        }
        guard answer.expected < 0 || answer.expected == size else {
            try? FileManager.default.removeItem(at: folder)
            throw ReadFailure("文件接收不完整，请重试")
        }
        return RelayDownload(status: status, file: kept)
    }

    func stream(_ request: RelayRequest) async throws -> RelayStream {
        try await stream(request, report: nil)
    }

    /// Collects connection metrics for the live stream when a report is supplied.
    func stream(_ request: RelayRequest, report: ConnectionReport?) async throws -> RelayStream {
        let (bytes, response) = try await streamSession.bytes(for: Self.urlRequest(request), delegate: report.map { ConnectionWatch(report: $0) })
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let source = bytes
        let chunks = AsyncThrowingStream<[UInt8], any Error> { continuation in
            let reader = Task {
                var buffer: [UInt8] = []
                buffer.reserveCapacity(4_096)
                do {
                    for try await byte in source {
                        buffer.append(byte)
                        // Each line goes on at once: an event ends with an empty line, and frames must not wait.
                        if byte == 0x0A || buffer.count >= 65_536 {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
        return RelayStream(status: status, chunks: chunks)
    }

    static func urlRequest(_ request: RelayRequest) -> URLRequest {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    static func response(_ data: Data, _ response: URLResponse) -> RelayResponse {
        guard let http = response as? HTTPURLResponse else { return RelayResponse(status: 0, body: data) }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return RelayResponse(status: http.statusCode, headers: headers, body: data)
    }
}

/// A download under way: started once, cancelled from the waiting task (even before it started), its bytes read
/// for progress.
nonisolated final class RunningDownload: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var tooLarge = false

    func start(_ task: URLSessionDownloadTask) {
        let cancelled = lock.withLock {
            self.task = task
            return self.cancelled
        }
        task.resume()
        if cancelled { task.cancel() }
    }

    func cancel() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        task?.cancel()
    }

    /// Over the limit: stopped like a cancel, and said as too large rather than as cancelled.
    func refuse() {
        let task = lock.withLock {
            tooLarge = true
            return self.task
        }
        task?.cancel()
    }

    var refused: Bool { lock.withLock { tooLarge } }

    /// The bytes received so far and the whole (-1 when the answer does not say).
    var counts: (got: Int64, total: Int64)? {
        lock.withLock { task.map { (got: $0.countOfBytesReceived, total: $0.countOfBytesExpectedToReceive) } }
    }
}

/// Hands a redirect back as the answer (a 3xx becomes an error upstream), like followRedirects(false).
/// The completion-handler form on purpose: Xcode 27.1's compiler crashes generating the bridge for the
/// async form of this delegate method (build 6adec0d6…, SILGen emitNativeToForeignThunk).
nonisolated final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Collects task metrics for the report and returns redirects to the caller for handling.
nonisolated final class ConnectionWatch: NSObject, URLSessionTaskDelegate, Sendable {
    private let report: ConnectionReport

    init(report: ConnectionReport) {
        self.report = report
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        report.collect(metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
