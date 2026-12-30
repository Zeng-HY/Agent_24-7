#if DEBUG
import Foundation
import UIKit

/// For the walks (-TeleplyStalls <file>): where the main thread stands whenever it has not answered for two seconds, where the app ended if
/// it did, and what SwiftUI left out (Following), as lines in that file. The tools of the machine give no stacks of an app in the simulator
/// (12-29).
nonisolated enum Stalls {
    private static let depth: Int32 = 96
    nonisolated(unsafe) private static var file: Int32 = -1
    nonisolated(unsafe) private static var main = pthread_self()
    /// Taken beforehand: the handler may come in the middle of taking memory.
    nonisolated(unsafe) private static let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 96)

    /// From the main thread, as the app starts.
    static func watch() {
        guard let path = UserDefaults.standard.string(forKey: "TeleplyStalls"), !path.isEmpty else { return }
        file = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard file >= 0 else { return }
        MainActor.assumeIsolated { UIWindow.noteTouches() }
        main = pthread_self()
        _ = frames
        signal(SIGUSR1) { _ in Stalls.stand() }
        NSSetUncaughtExceptionHandler { Stalls.note("END \($0.name.rawValue): \($0.reason ?? "")") }
        for one in [SIGILL, SIGTRAP, SIGABRT, SIGBUS, SIGSEGV, SIGFPE] {
            signal(one) { which in
                // Once only: whatever comes back to it then ends the app as it would have without this.
                signal(which, SIG_DFL)
                Stalls.note("END signal \(which)")
                Stalls.stand()
            }
        }
        Thread.detachNewThread {
            while true {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                var waited = 0
                while answered.wait(timeout: .now() + 2) == .timedOut {
                    waited += 2
                    note("STALL \(Date().timeIntervalSince1970) no answer for \(waited) s")
                    if waited <= 40 { pthread_kill(main, SIGUSR1) }
                }
                if waited > 0 { note("STALL \(Date().timeIntervalSince1970) it answers again") }
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
    }

    private static func stand() { backtrace_symbols_fd(frames, backtrace(frames, depth), file) }

    static func note(_ line: String) {
        guard file >= 0 else { return }
        let bytes = Array((line + "\n").utf8)
        _ = write(file, bytes, bytes.count)
    }

    static func tell(_ line: String) { note("SEEN \(Date().timeIntervalSince1970) " + line) }
}

/// An experiment: every touch that reaches the app.
extension UIWindow {
    static func noteTouches() {
        guard let old = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let new = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.notedSendEvent(_:))) else { return }
        method_exchangeImplementations(old, new)
    }

    @objc func notedSendEvent(_ event: UIEvent) {
        if event.type == .touches {
            for touch in event.allTouches ?? [] where touch.phase == .began || touch.phase == .ended || touch.phase == .cancelled {
                let at = touch.location(in: nil)
                let what = touch.phase == .began ? "down" : touch.phase == .ended ? "up" : "cancelled"
                Stalls.tell("touch \(what) \(Int(at.x)),\(Int(at.y)) after \(Int((ProcessInfo.processInfo.systemUptime - touch.timestamp) * 1000)) ms")
            }
        }
        notedSendEvent(event)
    }
}
#endif
