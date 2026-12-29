#if DEBUG
import QuartzCore
import SwiftUI
import UIKit

enum PanelNotes {
    static let on = UserDefaults.standard.object(forKey: "TeleplyPanelWay") != nil
    static let way = UserDefaults.standard.integer(forKey: "TeleplyPanelWay")
    static var old: Bool { way == 9 }
    static weak var head: UIView?
    static weak var page: UIViewController?
    private static var lines: [String] = []
    private static var timer: Timer?
    private static var link: CADisplayLink?
    private static let watch = PanelWatch()

    static func note(_ text: String) {
        guard on else { return }
        lines.append(String(format: "%.4f ", CACurrentMediaTime()) + text)
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { _ in MainActor.assumeIsolated { flush() } }
        link = CADisplayLink(target: watch, selector: #selector(PanelWatch.tick))
        link?.add(to: .main, forMode: .common)
    }

    private static func flush() {
        guard !lines.isEmpty, let path = UserDefaults.standard.string(forKey: "TeleplyStalls") else { return }
        let url = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("stalls-panel-\(way).txt")
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        lines = []
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

/// What the screen really shows, whenever it is another place than before.
final class PanelWatch: NSObject {
    private var last = ""

    @objc func tick() {
        var line = "SEEN"
        if let head = PanelNotes.head, let window = head.window, let layer = head.layer.presentation() {
            let at = layer.convert(CGPoint.zero, to: window.layer.presentation() ?? window.layer)
            line += String(format: " paper %.1f %.1f", at.x, at.y)
        }
        if let view = PanelNotes.page?.view, let window = view.window, let layer = view.layer.presentation() {
            let at = layer.convert(CGPoint.zero, to: window.layer.presentation() ?? window.layer)
            line += String(format: " page %.1f alpha %.2f", at.y, layer.opacity)
        }
        guard line != last else { return }
        last = line
        PanelNotes.note(line)
    }
}

/// Stands at the paper's upper left corner.
struct PanelHead: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        PanelNotes.head = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Hears when the page over the pages comes and goes, and whether that is a motion.
struct PanelProbe: UIViewControllerRepresentable {
    final class Probe: UIViewController {
        private func say(_ what: String, _ animated: Bool) {
            var top: UIViewController = self
            while let up = top.parent { top = up }
            PanelNotes.page = top
            let way = top.transitionCoordinator
            PanelNotes.note("PAGE \(what) animated \(animated) coordinator \(way.map { "\($0.isAnimated) \($0.transitionDuration)" } ?? "-") dismissed \(top.isBeingDismissed) \(type(of: top))")
        }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); say("will appear", animated) }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); say("did appear", animated) }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); say("will disappear", animated) }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); say("did disappear", animated) }
    }
    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ controller: Probe, context: Context) {}
}
#endif
