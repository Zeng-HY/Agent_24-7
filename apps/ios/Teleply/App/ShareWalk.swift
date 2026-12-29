#if DEBUG
import AVFoundation
import CoreTransferable
import TeleplyModel
import UIKit
import UniformTypeIdentifiers

nonisolated private struct Memo: Transferable {
    let file: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Audio) { SentTransferredFile($0.file) }
    }
}

/// -TeleplyShareWalk <n>: the system's share sheet over the app, with n short recordings handed over as files, without a name of their own.
enum ShareWalk {
    static func begin() {
        if let set = UserDefaults.standard.string(forKey: "TeleplyShareWays") { return ways(set) }
        let pictures = LaunchOptions.sharePictures
        guard let files = try? (1...max(1, LaunchOptions.shareWalk)).map({ try pictures ? picture($0) : recording($0) }) else { return }
        let sheet: UIActivityViewController
        if LaunchOptions.shareMixed {
            let providers = files.enumerated().map { index, file in provider(index, file, pictures ? "public.jpeg" : "com.apple.m4a-audio") }
            sheet = UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: providers))
        } else {
            sheet = UIActivityViewController(activityItems: files, applicationActivities: nil)
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: 80, width: 1, height: 1)
        top.present(sheet, animated: true)
    }

    private static func ways(_ set: String) {
        guard let files = try? (1...8).map({ try recording($0) }) else { return }
        watch()
        let kind = "com.apple.m4a-audio"
        var all: [NSItemProvider] = []
        if let whole = NSItemProvider(contentsOf: files[0]) { all.append(whole) }
        func add(_ make: (NSItemProvider) -> Void) {
            let provider = NSItemProvider()
            make(provider)
            all.append(provider)
        }
        let f = files
        add { $0.registerFileRepresentation(forTypeIdentifier: kind, fileOptions: [], visibility: .all) { done in
            say("asked 1"); done(f[1], false, nil); say("given 1"); return nil } }
        add { $0.registerFileRepresentation(forTypeIdentifier: kind, fileOptions: [], visibility: .all) { done in
            say("asked 2"); done(f[2], true, nil); say("given 2"); return nil } }
        add { $0.registerFileRepresentation(for: .mpeg4Audio, visibility: .all, openInPlace: false) { done in
            say("asked 3"); done(f[3], false, nil); say("given 3"); return nil } }
        add { $0.registerFileRepresentation(for: .mpeg4Audio, visibility: .all, openInPlace: true) { done in
            say("asked 4"); done(f[4], true, nil); say("given 4"); return nil } }
        add { $0.register(Memo(file: f[5])) }
        add { $0.registerFileRepresentation(forTypeIdentifier: kind, fileOptions: [], visibility: .all) { done in
            say("asked 6")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { done(f[6], false, nil); say("given 6") }
            return nil } }
        all.append(NSItemProvider(item: f[7] as NSURL, typeIdentifier: UTType.fileURL.identifier))
        let sheet: UIActivityViewController
        if set == "config" {
            sheet = UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: all))
        } else {
            sheet = UIActivityViewController(activityItems: all, applicationActivities: nil)
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        top.present(sheet, animated: true)
    }

    nonisolated private static func say(_ words: String) {
        guard let path = UserDefaults.standard.string(forKey: "TeleplyStalls") else { return }
        let url = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("share-host.txt")
        let line = Data((DiagnosticsLog.clock.string(from: Date()) + " " + words + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    /// What comes and goes in the folder where the system puts its copies.
    private static func watch() {
        let root = FileManager.default.temporaryDirectory
        Thread.detachNewThread {
            var before: Set<String> = []
            let end = Date(timeIntervalSinceNow: 240)
            while Date() < end {
                var now: Set<String> = []
                for top in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !top.hasPrefix("share-walk") {
                    now.insert(top)
                    let one = root.appendingPathComponent(top)
                    for next in (try? FileManager.default.contentsOfDirectory(atPath: one.path)) ?? [] {
                        now.insert(top + "/" + next)
                        for last in (try? FileManager.default.contentsOfDirectory(atPath: one.appendingPathComponent(next).path)) ?? [] {
                            now.insert(top + "/" + next + "/" + last)
                        }
                    }
                }
                for new in now.subtracting(before).sorted() { say("+ " + new) }
                for old in before.subtracting(now).sorted() { say("- " + old) }
                before = now
                usleep(2_000)
            }
        }
    }

    /// The three ways an app may take: the file itself; a file written when somebody asks, whose copy is gone again before the page can look
    /// at it; what is in the file.
    private static func provider(_ index: Int, _ file: URL, _ type: String) -> NSItemProvider {
        if index % 3 == 0, let whole = NSItemProvider(contentsOf: file) { return whole }
        let provider = NSItemProvider()
        if index % 3 == 1 {
            provider.registerFileRepresentation(forTypeIdentifier: type, visibility: .all) { done in
                done(file, false, nil)
                return nil
            }
        } else {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { done in
                done(try? Data(contentsOf: file), nil)
                return nil
            }
        }
        return provider
    }

    private static func place(_ number: Int, _ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-walk-\(number)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    private static func recording(_ number: Int) throws -> URL {
        let url = try place(number, Labels.pick("新录音", english: "New Recording") + " \(number).m4a")
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                                              AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000])
        if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100) {
            buffer.frameLength = buffer.frameCapacity
            buffer.floatChannelData?[0].update(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        return url
    }

    /// As large as the newest cameras make them.
    private static func picture(_ number: Int) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 8064, height: 6048)
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.6) { context in
            UIColor(hue: CGFloat(number) * 0.17, saturation: 0.5, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 2500, y: 1500, width: 3000, height: 3000))
        }
        let url = try place(number, "IMG_00\(number).JPG")
        try data.write(to: url)
        return url
    }
}
#endif
