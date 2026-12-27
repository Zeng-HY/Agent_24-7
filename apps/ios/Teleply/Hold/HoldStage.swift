import SwiftUI
import TeleplyModel
import TeleplyState

/// What a finger rests on, and what then can be done (docs/ios-desk/design.md §6). Words said meanwhile go to [what]; nothing
/// said brings the small menu of [actions].
struct HoldTarget {
    /// The same for the same thing: a row's place, "going|" + the capsule's id, "bar" and "bar|page" for the two black bars, a
    /// message's id + "|" + a passage's number.
    let id: String
    /// Who gets the words when the finger is lifted where it is. Nil with [heard]; and nil without it where nothing can be said,
    /// the person's own messages: then nobody listens, and the small menu of [actions] comes at once.
    var what: SayTarget?
    /// What it is called: 「装修报价」, or a passage's first words. For VoiceOver.
    var name: String
    var actions: [HoldAction] = []
    /// The part that stays bright, in the held view's own space; nil: all of it.
    var part: CGRect?
    /// Its corners.
    var radius: CGFloat = Look.rowRadius
    /// Words for this very page, not for an assistant (全部: what to look for).
    var heard: ((String) -> Void)?

    /// One of the black bars, which shrinks a little under the finger instead of a hole around it.
    var isBar: Bool { id == "bar" || id == "bar|page" }
}

struct HoldAction: Identifiable {
    let id: String
    /// In the phone's language already.
    let title: String
    let symbol: String
    var danger = false
    let run: () -> Void
}

/// Words that shall be changed with the keyboard: the bar of the page they belong to takes them.
struct HeldWords: Identifiable {
    let id = UUID()
    let target: SayTarget?
    let text: String

    /// They go on with this conversation, or answer it: its own box takes them.
    func goOn(_ item: DeskItem?) -> Bool {
        guard let item, let target else { return false }
        switch target {
        case .chat(let mine, _), .answer(let mine, _): return mine.key == item.key
        case .fresh, .hand: return false
        }
    }
}

/// One sentence about the last hold, in the phone's language already: 没发, no microphone, 好了，按住就能说.
struct HoldNote: Equatable, Identifiable {
    let id = UUID()
    let text: String
}

/// The one hold of the window: made by RootView, drawn by [HoldLayer] over everything.
@Observable
final class HoldStage {
    /// A finger rests on something, or pulls a row aside.
    var busy = false {
        didSet { if oldValue, !busy { ended = Date() } }
    }
    /// The id of what is held, from the first moment until it is let go and its small menu has closed; nil: nothing. Only the hold
    /// sets it.
    private(set) var holding: String?
    /// 改成打字, and 改一下. Whoever takes them sets this to nil: the open conversation's own box those that go on with it or answer
    /// it ([HeldWords.goOn]); every other one the bar that [barPlace] names.
    var typed: HeldWords?
    /// Words for somebody else than the open conversation: the bar of its page is a text box for them until they are sent or
    /// dropped. Only PageBar sets it.
    var other: HeldWords?
    /// Said by the bar for three seconds, then nil again. Only the hold sets it.
    private(set) var note: HoldNote?
    @ObservationIgnored private var ended = Date.distantPast

    /// The lift that ends a hold or a pull is not a tap on what lies under it.
    var tapsAllowed: Bool { !busy && Date().timeIntervalSince(ended) > 0.3 }

    /// [action] unless the tap ended a hold or a pull.
    func tap(_ action: @escaping () -> Void) -> () -> Void {
        return { if self.tapsAllowed { action() } }
    }
}

/// The two bars of a window: the first page's, and the open conversation's.
enum BarPlace { case home, page }

/// Which of them says something about [target], and takes the words that shall be changed for it; nil: no conversation in
/// particular. The one that is on the screen; where both are ([beside], EnvironmentValues.homeBeside), the conversation's own
/// only for what goes to this very conversation.
func barPlace(_ model: AppModel, beside: Bool, about target: SayTarget?) -> BarPlace {
    guard model.screen == .reading else { return .home }
    guard beside else { return .page }
    guard let key = target?.item?.key else { return .home }
    return key == model.openItem?.key ? .page : .home
}

/// The dimmed page with the bright hole, the card with the words, the strip of assistants and the small menu.
struct HoldLayer: View {
    let model: AppModel

    var body: some View { EmptyView() }
}

extension View {
    /// Hold it and speak. [target] is asked when the hold begins, with the finger's place in this view; nil: nothing happens. It
    /// leaves taps and scrolling alone.
    func holdToSay(_ target: @escaping (CGPoint) -> HoldTarget?) -> some View { self }
}
