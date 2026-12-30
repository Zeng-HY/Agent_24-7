import CoreTransferable
import Foundation
import MetricKit
import TeleplyModel
import UIKit
import UniformTypeIdentifiers

nonisolated extension DiagnosticsLog {
    /// The whole record as a text file in the temporary folder, for the share sheet.
    func writeFile() throws -> URL {
        let info = Bundle.main.infoDictionary ?? [:]
        var text = "遥应诊断记录\n"
        text += "版本 \(info["CFBundleShortVersionString"] as? String ?? "?")（\(info["CFBundleVersion"] as? String ?? "?")）\n"
        text += "系统 iOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        text += "导出 \(Self.clock.string(from: Date()))\n\n"
        text += "最近的请求和记录\n" + recent.joined(separator: "\n") + "\n"
        let reports = CrashReports.saved()
        text += "\n系统收集的崩溃报告（\(reports.count) 份）\n"
        for report in reports { text += "\n" + report + "\n" }
        // The page in the system's share sheet runs by itself and has lines of its own.
        if let page = MediaGroup.notes { text += "\n" + Labels.pick("分享页最近一次", english: "The share page, last time") + "\n" + page }
        let stamp = Self.clock.string(from: Date()).replacingOccurrences(of: ":", with: "").replacingOccurrences(of: " ", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-diagnostics-\(stamp).txt")
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}

/// The file 导出诊断记录 hands to the share sheet, written when it is shared.
nonisolated struct DiagnosticsExport: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { _ in
            SentTransferredFile(try DiagnosticsLog.shared.writeFile())
        }
    }
}

/// Crash and hang reports MetricKit delivers (usually on the next launch), kept as JSON in the app's folder; the
/// last five go into 诊断记录.
nonisolated final class CrashReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashReports()

    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { Self.save(payload.jsonRepresentation()) }
    }

    private static var folder: URL {
        StoreFolder.url().appendingPathComponent("diagnostics", isDirectory: true)
    }

    private static func save(_ json: Data) {
        let folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "crash-\(Int(Date().timeIntervalSince1970 * 1000)).json"
        try? json.write(to: folder.appendingPathComponent(name), options: .atomic)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("crash-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for old in files.dropLast(5) { try? FileManager.default.removeItem(at: old) }
    }

    static func saved() -> [String] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("crash-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}
