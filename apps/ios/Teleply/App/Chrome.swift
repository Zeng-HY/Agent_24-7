import SwiftUI

/// How the panel of a new conversation was asked for: on the main page by the words, the model, the plus or the microphone; by a
/// first message that did not go out for another folder, or another name for the new one; by a system key for a picture.
enum NewEntry {
    case write, choose, add, speak, folders, rename, camera, photos

    /// Only the microphone listens while the panel is still on its way. A page over it cannot open yet, and a keyboard that comes then
    /// is measured against the wrong edge: the foot stayed a whole keyboard too high (12-29).
    var waits: Bool { self != .speak }
}

/// What the window shows on top of the pages: 设置 and the sidebar. Kept apart from the app's state because only
/// the screen cares (Android ReaderViewModel keeps its own settings and drawer flags for the same reason).
@Observable
final class Chrome {
    var settings = false
    /// Set right before the panel opens; the panel takes it once it stands.
    var newEntry: NewEntry?
    // Keep the source through dismissal even after the panel consumes newEntry.
    var newBoxSource: Namespace.ID?
    /// The gold bar of the main page: the haze and the glow follow it, and a finger on it does not pull the list out.
    let pull = GoldPull()
    private(set) var drawer = false
    /// A rightward pan first closes the current conversation's inspector.
    var conversationDetails = false
    /// Goes up each time the sidebar opens, so its sources arrive again (web lbrRowIn).
    private(set) var drawerOpenings = 0
    /// Where the source chips are on screen while they scroll sideways: a swipe there moves them, not the sidebar.
    @ObservationIgnored var noPull: CGRect = .null
    /// When a drag last moved or ended, the sidebar's or one it left alone. The row under the finger takes the lift as a tap (the
    /// 0.4.1 tour: a swipe right on a row opened that conversation under the sidebar), so rows and the sidebar's buttons act
    /// through [tap].
    @ObservationIgnored var pulledAt = Date.distantPast

    var tapsAllowed: Bool { Date().timeIntervalSince(pulledAt) > 0.3 }

    /// [action] a tenth of a second after its tap, unless that tap ended a sidebar swipe. The row hears the lift
    /// before the swipe has told anyone it moved (0.4.2 tour), so it is asked again a moment later.
    func tap(_ action: @escaping () -> Void) -> () -> Void {
        {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                if self.tapsAllowed { action() }
            }
        }
    }

    func openDrawer() {
        drawerOpenings += 1
        drawer = true
    }

    func closeDrawer() {
        drawer = false
    }
}

/// For a button that both looks show: `@TapGuard private var tap`, `Button(action: tap { … })`. The tap counts unless it was the end
/// of something else, a swipe of the sidebar in the old look, a hold, a pull or a scroll in the new one (HoldStage.tapsAllowed).
@propertyWrapper
struct TapGuard: DynamicProperty {
    @Environment(\.newLook) private var newLook
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var stage

    var wrappedValue: (@escaping () -> Void) -> () -> Void {
        let newLook = newLook, chrome = chrome, stage = stage
        return { action in newLook ? stage.tap(action) : chrome.tap(action) }
    }
}
