import SwiftUI
import UIKit

/// The clock in white above the black page while the phone is light. The bar of the phone asks only the window, and that one is told to be
/// light (外观); nothing the page itself says about its bar helps. So a clear window stands above it for as long as the page is black.
struct LightClock: UIViewControllerRepresentable {
    let on: Bool

    func makeUIViewController(context: Context) -> Child { Child() }
    func updateUIViewController(_ child: Child, context: Context) { child.on = on }

    final class Child: UIViewController {
        var on = false { didSet { if on != oldValue { apply() } } }
        /// The page stands there and is not on its way out.
        private var here = false
        private var cover: UIWindow?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            here = true
            apply()
        }

        /// Also after a swipe back that was given up.
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            here = true
            apply()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            here = false
            apply()
        }

        private func apply() {
            guard on, here, let scene = view.window?.windowScene else {
                cover?.isHidden = true
                cover = nil
                return
            }
            guard cover == nil else { return }
            let window = Clear(windowScene: scene)
            window.windowLevel = .normal + 1
            window.isUserInteractionEnabled = false
            window.accessibilityElementsHidden = true
            window.backgroundColor = .clear
            window.rootViewController = White()
            window.isHidden = false
            cover = window
        }
    }

    /// It never takes the keyboard, and nobody who asks for the key window gets it.
    private final class Clear: UIWindow {
        override var canBecomeKey: Bool { false }
    }

    private final class White: UIViewController {
        override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
        }
    }
}
