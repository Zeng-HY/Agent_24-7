#if DEBUG
import AVFoundation
import TeleplyModel
import UIKit

/// -TeleplyShareWalk <n>: the system's share sheet over the app, with n short recordings handed over as files, without a name of their own.
enum ShareWalk {
    static func begin() {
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
