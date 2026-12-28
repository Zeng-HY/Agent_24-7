#if targetEnvironment(simulator) && TELEPLY_SHARE_FIXTURE
// Build this branch as a standalone, simulator-only source application. It has
// its own bundle ID, no entitlements, no network and no access to the inbox.
import AVFoundation
import SwiftUI
import UIKit

@main
struct LocalShareSource: App {
    @State private var batch: ShareBatch?
    @State private var failure = ""

    struct ShareBatch: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 34) {
                Button("Share audio") { prepare(extra: false) }.accessibilityIdentifier("share.audio")
                Button("Share both files") { prepare(extra: true) }.accessibilityIdentifier("share.both")
                Text(failure)
            }
            .sheet(item: $batch) { items in SystemShare(urls: items.urls) }
        }
    }

    @MainActor private func prepare(extra: Bool) {
        do {
            let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let audio = root.appendingPathComponent(extra ? "Notes.m4a" : "Memo.m4a")
            do {
                let file = try AVAudioFile(forWriting: audio, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000
                ])
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                buffer.frameLength = buffer.frameCapacity
                buffer.floatChannelData?[0].update(repeating: 0, count: Int(buffer.frameLength))
                try file.write(from: buffer)
            }
            var result = [audio]
            if extra {
                let pdf = root.appendingPathComponent("Summary.pdf")
                let sheet = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 360))
                try sheet.writePDF(to: pdf) { context in
                    context.beginPage()
                    ("Simulator PDF" as NSString).draw(at: CGPoint(x: 24, y: 36), withAttributes: nil)
                }
                result.append(pdf)
            }
            batch = ShareBatch(urls: result)
        } catch { failure = String(describing: error) }
    }
}

private struct SystemShare: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

#elseif targetEnvironment(simulator)
import XCTest

final class ShareSheetTests: XCTestCase {
    /// Run only on a disposable simulator with the companion installed. Leave
    /// the batches unread so the calling test can verify every byte separately.
    @MainActor func testSystemHandoff() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TELEPLY_SHARE_FIXTURE"] == "1",
              let output = environment["SHOTS_DIR"] else { throw XCTSkip("Requires the external simulator fixture") }
        continueAfterFailure = false
        let host = XCUIApplication(bundleIdentifier: "com.example.teleplysimulation.localfiles")
        host.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let app = XCUIApplication()
        // Ensure the target and its extensions are registered. Do not log in,
        // open a demo account, or grant access to the user's photos.
        app.launch()
        app.terminate()
        func snap(_ name: String) {
            let path = URL(fileURLWithPath: output).appendingPathComponent("desk-share-" + name + ".png")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: path)
        }
        func item(_ names: [String]) -> XCUIElement {
            host.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", names)).firstMatch
        }
        func failure(_ name: String) {
            snap(name)
            print("External fixture:", host.debugDescription.suffix(13000))
            XCTFail("Share sheet did not reach " + name)
        }
        for kind in ["audio", "both"] {
            host.launch()
            let start = host.buttons["share." + kind]
            guard start.waitForExistence(timeout: 20) else { failure(kind + "-start"); return }
            start.tap()
            let teleply = item(["Teleply", "遥应"])
            if !teleply.waitForExistence(timeout: 12) {
                let more = item(["More", "更多"])
                guard more.waitForExistence(timeout: 8) else { failure(kind + "-more"); return }
                more.tap()
                guard teleply.waitForExistence(timeout: 12) else { failure(kind + "-apps"); return }
            }
            snap(kind + "-menu")
            teleply.tap()
            let add = item(["Add to Teleply", "添加到遥应"])
            guard add.waitForExistence(timeout: 18) else { failure(kind + "-open"); return }
            snap(kind + "-preview")
            add.tap()
            guard item(["Added", "已添加"]).waitForExistence(timeout: 20) else { failure(kind + "-copy"); return }
            snap(kind + "-saved")
            let done = host.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成"])).firstMatch
            guard done.waitForExistence(timeout: 8) else { failure(kind + "-done"); return }
            done.tap()
            XCTAssertTrue(item(["Added", "已添加"]).waitForNonExistence(timeout: 12))
            host.terminate()
        }
    }
}
#endif
