import Foundation

public enum LocalAsset {
    private static let types = ["status.html": "text/html", "tokens.css": "text/css", "status.js": "text/javascript",
                                "qr-download.svg": "image/svg+xml", "clips/approve-demo.webm": "video/webm",
                                "clips/codex-hooks.webm": "video/webm"]
    public static func resolve(_ url: URL) -> (path: String, mime: String)? {
        guard url.scheme == "teleply", url.host == "desktop", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil, url.path.hasPrefix("/") else { return nil }
        let path = String(url.path.dropFirst())
        guard let mime = types[path] else { return nil }
        return (path, mime)
    }
}
