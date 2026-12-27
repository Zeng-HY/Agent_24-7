import SwiftUI
import UIKit

/// What was asked for and what came of it, in milliseconds from the last step on.
enum Trace {
    static var start = CACurrentMediaTime()
    static var lines: [String] = []
    static func begin() { start = CACurrentMediaTime(); lines = [] }
    static func add(_ what: String) { if lines.count < 90 { lines.append("\(Int((CACurrentMediaTime() - start) * 1000)) \(what)") } }
}

/// Where rows stand on the screen in every frame; only changes are kept.
final class Follower: NSObject {
    private var link: CADisplayLink?
    private var ids: [String] = []
    private var start = CACurrentMediaTime()
    private var last = 0.0
    private var seen: [String: [(Int, Double)]] = [:]
    private var slow: [String] = []

    func begin(_ ids: [String]) {
        link?.invalidate()
        self.ids = ids
        (seen, slow, last) = ([:], [], 0)
        start = CACurrentMediaTime()
        tick()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        let now = (CACurrentMediaTime() - start) * 1000
        if last > 0, now - last > 45 { slow.append("\(Int(now)):\(Int(now - last))") }
        last = now
        for id in ids {
            guard let y = Markers.y(id) else { continue }
            let at = (Double(y) * 10).rounded() / 10
            if seen[id]?.last?.1 != at { seen[id, default: []].append((Int(now), at)) }
        }
    }

    /// id=ms:y,ms:y … and at last the frames that took longer than two: slow=ms:how long,…
    func end() -> String {
        link?.invalidate()
        link = nil
        let rows = ids.map { id in id + "=" + (seen[id] ?? []).map { "\($0.0):\($0.1)" }.joined(separator: ",") }
        return (rows + ["slow=" + slow.joined(separator: ",")]).joined(separator: " ")
    }
}

/// One line for every step, straight into a file on the computer the simulator runs on.
enum Notes {
    static var count = 0

    static func write(_ name: String, _ facts: String, _ paths: String) {
        count += 1
        let title = UserDefaults.standard.string(forKey: "title") ?? ""
        let line = "\(title)|\(count)|\(name)|\(facts)|\(paths)|\(Trace.lines.joined(separator: "; "))\n"
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("final.txt")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    static func done() {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        try? Data("done".utf8).write(to: URL(fileURLWithPath: folder).appendingPathComponent("done"))
    }
}
