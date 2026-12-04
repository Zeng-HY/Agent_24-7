import AppKit
import ApplicationServices
import UniformTypeIdentifiers

@MainActor
enum AccessibilityHelper {
    static var trusted: Bool { AXIsProcessTrusted() }
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    static func export(healthy: Bool, backend: BackendRunner) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Teleply-diagnostics.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let report: [String: Any] = ["accessibilityTrusted": trusted, "localBackendHealthy": healthy,
                                     "backendRunning": backend.running, "exitCode": backend.exitCode.map { NSNumber(value: $0) } ?? NSNull(),
                                     "system": ProcessInfo.processInfo.operatingSystemVersionString]
        do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: dest, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }
}
