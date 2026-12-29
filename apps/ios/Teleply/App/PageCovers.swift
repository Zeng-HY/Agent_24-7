import PhotosUI
import QuickLook
import UIKit

/// What lies over the pages of the window now, the lowest first: sheets, menus and questions.
struct PageCovers {
    private let covers: [UIViewController]

    init() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var found: [UIViewController] = []
        var next = scene?.keyWindow?.rootViewController?.presentedViewController
        while let cover = next {
            found.append(cover)
            next = cover.presentedViewController
        }
        covers = found
    }

    var count: Int { covers.count }

    var moving: Bool { covers.contains { $0.isBeingPresented || $0.isBeingDismissed } }

    /// From the [base]th on: a question that only the person can answer.
    func asks(from base: Int) -> Bool { covers.dropFirst(base).contains { $0 is UIAlertController } }

    /// Work that would be lost, or a page of the system in the middle of something.
    func locked(from base: Int) -> Bool {
        covers.dropFirst(base).contains { $0.isModalInPresentation || $0 is UIActivityViewController || Self.picks($0) }
    }

    private static func picks(_ page: UIViewController) -> Bool {
        page is UIImagePickerController || page is PHPickerViewController || page is UIDocumentPickerViewController
            || page.children.contains(where: picks)
    }

    /// Puts them away as a swipe down would. Whoever showed one has to hear that it is gone, or it never comes up again.
    func putAway(from base: Int) {
        let gone = covers.dropFirst(base)
        guard let below = gone.first?.presentingViewController else { return }
        let told = gone.reversed().compactMap { cover in cover.presentationController.map { ($0, $0.delegate) } }
        let looks = gone.compactMap { $0 as? QLPreviewController }
        below.dismiss(animated: true) {
            for look in looks { look.delegate?.previewControllerDidDismiss?(look) }
            for (controller, delegate) in told { delegate?.presentationControllerDidDismiss?(controller) }
        }
    }
}
