#if DEBUG
import AVFoundation
import TeleplyModel
import UIKit

/// -TeleplyShareWalk <n>: the system's share sheet over the app, with n short recordings handed over the way 语音备忘录 does it: one
/// provider each that writes its file when asked, and no name but the file's own.
enum ShareWalk {
    static func begin() {
        let pictures = LaunchOptions.sharePictures
        guard let files = try? (1...max(1, LaunchOptions.shareWalk)).map({ try pictures ? picture($0) : recording($0) }) else { return }
        let providers = files.map { file in
            let provider = NSItemProvider()
            provider.registerFileRepresentation(forTypeIdentifier: pictures ? "public.jpeg" : "com.apple.m4a-audio", visibility: .all) { done in
                done(file, false, nil)
                return nil
            }
            return provider
        }
        let sheet = UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: providers))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: 80, width: 1, height: 1)
        top.present(sheet, animated: true)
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
