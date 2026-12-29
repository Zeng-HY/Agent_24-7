#if DEBUG
import SwiftUI
import UIKit

enum ListTry {
    static let on = UserDefaults.standard.object(forKey: "TeleplyListWay") != nil
    static let way = UserDefaults.standard.integer(forKey: "TeleplyListWay")

    /// What VoiceOver finds, going from the windows down.
    static func look(_ name: String) {
        guard on, let path = UserDefaults.standard.string(forKey: "TeleplyStalls") else { return }
        var lines = ["== way \(way) \(name)"]
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where !window.isHidden { reach(window, 0, &lines) }
        }
        let url = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("stalls-list-\(way).txt")
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func reach(_ one: NSObject, _ depth: Int, _ lines: inout [String]) {
        guard depth < 90, lines.count < 300 else { return }
        let space = String(repeating: " ", count: min(depth, 40))
        let id = one.responds(to: Selector(("accessibilityIdentifier"))) ? (one.value(forKey: "accessibilityIdentifier") as? String ?? "") : ""
        if one.accessibilityElementsHidden { lines.append(space + "HIDDEN \(type(of: one)) [\(id)]"); return }
        if one.isAccessibilityElement { lines.append(space + "\((one.accessibilityLabel ?? "-").prefix(24)) [\(id)]"); return }
        if let list = one.accessibilityElements, !list.isEmpty {
            if !id.isEmpty { lines.append(space + "in [\(id)] \(list.count)") }
            for next in list { if let next = next as? NSObject { reach(next, depth + 1, &lines) } }
            return
        }
        guard let view = one as? UIView else { return }
        for next in view.subviews where !next.isHidden && next.alpha > 0.01 { reach(next, depth + 1, &lines) }
    }
}

struct ListTryInside: ViewModifier {
    let open: Bool
    func body(content: Content) -> some View {
        switch ListTry.way {
        case 1: content.accessibilityHidden(!open)
        case 3, 5: content.accessibilityHidden(true, isEnabled: !open)
        default: content
        }
    }
}
#endif
