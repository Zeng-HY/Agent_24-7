import Darwin
import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class BackendRunner {
    let data: URL = {
        if let override = ProcessInfo.processInfo.environment["AR_DATA_DIR"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Teleply", isDirectory: true)
    }()
    private var child: Process?
    private var binding: Process?
    var running: Bool { child?.isRunning == true }
    private(set) var exitCode: Int32?
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    private func launch(script: String, arguments: [String], finished: @escaping @MainActor (Int32, Int32) -> Void) throws -> Process {
        let root = Bundle.main.resourceURL!
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let log = data.appendingPathComponent("backend.log")
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let fd = open(log.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let process = Process()
        process.executableURL = root.appendingPathComponent("python/bin/python3")
        let backend = root.appendingPathComponent("backend")
        process.arguments = [backend.appendingPathComponent(script).path] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["AR_DATA_DIR": data.path, "PYTHONNOUSERSITE": "1", "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1"]
        ) { _, new in new }
        process.currentDirectoryURL = data
        process.standardError = handle
        process.standardOutput = handle
        let logURL = log
        process.terminationHandler = { ended in
            let pid = ended.processIdentifier
            let code = ended.terminationStatus
            Task { @MainActor in
                if let out = try? FileHandle(forWritingTo: logURL) {
                    defer { try? out.close() }
                    _ = try? out.seekToEnd()
                    try? out.write(contentsOf: Data("backend exit: \(code)\n".utf8))
                }
                finished(pid, code)
            }
        }
        try process.run()
        return process
    }

    func start() throws {
        guard !running else { return }
        let modeURL = Bundle.main.resourceURL!.appendingPathComponent("backend/mode")
        let mode = try String(contentsOf: modeURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        child = try launch(script: "relay_desktop.py", arguments: [mode]) { [weak self] pid, code in
            if self?.child?.processIdentifier == pid { self?.exitCode = code }
        }
        exitCode = nil
    }

    func rebind(completion: @escaping @MainActor (Bool) -> Void) throws {
        guard binding == nil else { return }
        binding = try launch(script: "mac_rebind.py", arguments: []) { [weak self] pid, code in
            guard self?.binding?.processIdentifier == pid else { return }
            self?.binding = nil
            completion(code == 0)
        }
    }

    func cancelBinding() {
        if let binding, binding.isRunning { binding.terminate() }
        binding = nil
    }

    func stop() {
        guard let child, child.isRunning else { return }
        child.terminate()
        let deadline = Date().addingTimeInterval(2)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
    }

    func healthy() async -> Bool {
        struct Config: Decodable { let port: Int; let token: String }
        guard running, let bytes = try? Data(contentsOf: data.appendingPathComponent("remote_config.json")),
              let cfg = try? JSONDecoder().decode(Config.self, from: bytes), (1...65535).contains(cfg.port),
              cfg.token.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              let url = URL(string: "http://127.0.0.1:\(cfg.port)/api/status") else { return false }
        var req = URLRequest(url: url, timeoutInterval: 2)
        req.setValue("lbr=" + cfg.token, forHTTPHeaderField: "Cookie")
        guard let (body, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        return running && payload["ok"] as? Bool == true
    }
}
