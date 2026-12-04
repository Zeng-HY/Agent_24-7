import Foundation
import WebKit
import MacCore

@MainActor
final class LocalPage: NSObject, WKURLSchemeHandler {
    static let start = URL(string: "teleply://desktop/status.html")!
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let asset = LocalAsset.resolve(url),
              let root = Bundle.main.resourceURL?.appendingPathComponent("desktop_ui") else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        do {
            let data = try Data(contentsOf: root.appendingPathComponent(asset.path))
            task.didReceive(URLResponse(url: url, mimeType: asset.mime, expectedContentLength: data.count,
                                         textEncodingName: asset.mime.hasPrefix("text/") ? "utf-8" : nil))
            task.didReceive(data)
            task.didFinish()
        } catch { task.didFailWithError(error) }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
