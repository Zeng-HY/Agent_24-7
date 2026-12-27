import SwiftUI
import UIKit

/// Keep the old pixels above the live scroll view. Its position and the keyboard then survive the change of paper.
enum PaperFall {
    private static weak var cover: UIView?

    /// [frame]: the page in the window. The cover is as tall as the window, so that the title and the bar change with the paper.
    static func run(_ frame: CGRect, wipe: Bool, change: () -> Void) {
        // Two of them would show a page that was never there.
        if let old = cover {
            old.removeFromSuperview()
            change()
            return
        }
        guard !frame.isEmpty, !UIAccessibility.isReduceMotionEnabled, let window = window(for: frame),
              window.rootViewController?.presentedViewController == nil else {
            change()
            return
        }
        let whole = CGRect(x: frame.minX, y: 0, width: frame.width, height: window.bounds.height)
        guard let cover = window.resizableSnapshotView(from: whole, afterScreenUpdates: false, withCapInsets: .zero) else {
            change()
            return
        }
        cover.frame = whole
        self.cover = cover
        cover.isUserInteractionEnabled = false
        cover.isAccessibilityElement = false
        cover.accessibilityElementsHidden = true
        window.addSubview(cover)
        change()
        DispatchQueue.main.async {
            if wipe {
                let mask = UIView(frame: cover.bounds)
                mask.backgroundColor = UIColor(Look.black)
                cover.mask = mask
                UIView.animate(withDuration: 0.45, delay: 0, options: .curveEaseInOut) {
                    mask.frame = cover.bounds.offsetBy(dx: 0, dy: cover.bounds.height)
                } completion: { _ in cover.removeFromSuperview() }
            } else {
                UIView.animate(withDuration: 0.25) {
                    cover.alpha = 0
                } completion: { _ in cover.removeFromSuperview() }
            }
        }
    }

    private static func window(for frame: CGRect) -> UIWindow? {
        let windows: [UIWindow] = UIApplication.shared.connectedScenes.compactMap { scene in
            guard scene.activationState == .foregroundActive, let window = (scene as? UIWindowScene)?.keyWindow,
                  window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
            return window
        }
        // A local frame alone cannot distinguish two equally sized scenes.
        return windows.count == 1 ? windows.first : nil
    }
}
