import SwiftUI
import UIKit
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

struct Held {
    enum Choice: Equatable {
        case drop, app(String), type
    }

    enum Phase: Equatable { case speaking, waiting, menu }

    let token = UUID()
    let target: HoldTarget
    let frame: CGRect
    let start: CGPoint
    var choice: Choice?
    var phase: Phase = .speaking
    let choices: [Choice]
    var message: String?
    var denied = false

    var destination: SayTarget? {
        guard let what = target.what, case let .app(app) = choice, app != what.app else { return target.what }
        return what.given(to: app)
    }

    /// Nothing said brings the small menu: the finger is where it was, and there is something to choose.
    var hasMenu: Bool { destination == target.what && !target.isBar && !target.actions.isEmpty }
}

/// A private text box per recording. It outlives the finger while that same proposal is still open.
@Observable
private final class HoldRecording {
    let input: VoiceInput
    let key: ChatKey
    var spoken = ""
    var proposal: String?
    var search: ((String) -> Void)?
    var last = ""

    init(input: VoiceInput, key: ChatKey) {
        self.input = input
        self.key = key
    }

    func matches(_ box: SayBox) -> Bool {
        guard let proposal, let words = box.words else { return false }
        return words.id == proposal && words.stage == .counting && words.open
    }
}

/// The one hold of the window: made by RootView, drawn by [HoldLayer] over everything.
@Observable
final class HoldStage {
    /// A finger rests on something, or pulls a row aside.
    var busy = false {
        didSet { if oldValue, !busy { ended = Date() } }
    }
    /// A finger lies on the glass; and it has already done something that is no tap: it went somewhere, stopped a gliding list, or its
    /// long press put the keyboard away. [FingerWatch] looks at every finger of the window for this.
    @ObservationIgnored private(set) var touched = false
    @ObservationIgnored private var spent = false
    @ObservationIgnored private var lifted = Date.distantPast
    @ObservationIgnored private var hushed = Date.distantPast
    /// Somebody speaks into the conversation's own box, which sets this: there is one microphone, so nothing is held meanwhile.
    @ObservationIgnored var dictating = false
    /// The open conversation sets this. What stands in it and is about to unfold or fold because it was tapped calls it first: that line
    /// then stays under the finger and makes room below it, instead of running off with the end of the page.
    @ObservationIgnored var unfolds: () -> Void = {}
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
    @ObservationIgnored private var began = Date.distantPast
    @ObservationIgnored private var ended = Date.distantPast

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let ears = VoiceInput()
    private(set) var voice = VoiceInput()
    private(set) var held: Held?
    @ObservationIgnored var keyboard = false
    @ObservationIgnored var background = false
    @ObservationIgnored private var recording: HoldRecording?
    @ObservationIgnored private var proposed: HoldRecording?
    @ObservationIgnored private var finding: HoldRecording?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var permission: Task<Void, Never>?
    @ObservationIgnored private let feedback = UISelectionFeedbackGenerator()
    @ObservationIgnored private var owner: (scope: String, device: String?, account: String?)?
    private var simulated: String?
    private var window = CGRect.zero
    private var safe = CGRect.zero

    var heard: String {
        if let simulated { return simulated }
        guard let recording else { return "" }
        return recording.spoken.isEmpty ? voice.heard + voice.partial : recording.spoken
    }

    var levels: [Float] {
        if let simulated {
            guard !simulated.isEmpty else { return [] }
            return [0.1, 0.2, 0.4, 0.8, 0.3, 0.6, 0.4, 0.2, 0.6, 0.9, 0.5, 0.3, 0.1,
                    0.2, 0.5, 0.8, 0.4, 0.6, 0.3, 0.2, 0.4, 0.6, 0.9, 0.5, 0.3, 0.1]
        }
        return recording == nil ? [] : voice.levels
    }

    func resize(window: CGRect, safe: CGRect) {
        self.window = window
        self.safe = safe
    }

    func plan(for held: Held) -> HoldPlan {
        HoldPlan(frame: held.frame, start: held.start, window: window, safe: safe, count: held.choices.count)
    }

    private func choices(_ target: HoldTarget, _ model: AppModel) -> [Held.Choice] {
        var apps: [String] = []
        if target.heard == nil, let what = target.what {
            if let item = what.item {
                apps = [item.app] + model.others(than: item)
            } else {
                apps = model.freshApps
            }
        }
        let assistants: [Held.Choice] = apps.map { .app($0) }
        return [.drop] + assistants + [.type]
    }

    private func show(_ text: String) {
        let next = HoldNote(text: text)
        note = next
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.note == next { self?.note = nil }
        }
    }

    private func sameOwner(_ model: AppModel) -> Bool {
        guard let owner else { return false }
        return owner.scope == model.scope && owner.device == model.device?.id && owner.account == model.account?.email
            && (model.screen == .chats || model.screen == .reading)
    }

    /// Asked before a hold begins. Refused, the touch stays with what lies there, and the list can still be scrolled with it.
    func mayHold() -> Bool {
        guard !busy, held == nil, !spent, !dictating, let model, model.screen == .chats || model.screen == .reading else { return false }
        guard keyboard else { return true }
        // With the keyboard up a long press puts it away, and that is all it does.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        spend()
        return false
    }

    func begin(_ target: HoldTarget, frame: CGRect, start: CGPoint) -> UUID? {
        guard !busy, held == nil, let model, model.screen == .chats || model.screen == .reading else { return nil }
        // Whatever ends this hold, also iOS asking for the microphone with the finger still down: its lift is no tap.
        spend()
        permission?.cancel()
        note = nil
        finding = nil
        owner = (model.scope, model.device?.id, model.account?.email)
        busy = true
        began = Date()
        holding = target.id
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let item = Held(target: target, frame: frame, start: start, choices: choices(target, model))
        held = item
        if target.what == nil && target.heard == nil {
            held?.phase = .menu
        } else if let words = LaunchOptions.fakeVoice {
            simulate(words)
        } else {
            voice = VoiceInput(like: ears)
            listen(target, model)
        }
        return held?.token
    }

    private func simulate(_ words: String) {
        simulated = ""
        timer = Task { [weak self] in
            for letter in words {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.simulated?.append(letter)
            }
        }
    }

    private func listen(_ target: HoldTarget, _ model: AppModel) {
        guard ears.route != nil, let device = model.device else {
            held?.message = L("语音还没准备好，松手打字")
            return
        }
        switch voice.gate(model) {
        case .closed(let text):
            held?.message = text
            held?.denied = true
        case .ask:
            end()
            permission = Task { [weak self, voice] in
                let problem = await voice.askPermission(model)
                guard let self, !Task.isCancelled, self.sameOwner(model) else { return }
                self.show(problem ?? L("好了，按住就能说"))
            }
        case .open:
            let item = target.what?.item
            let key = ChatKey(scope: model.scope, device: device.id, app: target.what?.app ?? model.app, chat: item?.chat ?? "@new")
            let line = HoldRecording(input: voice, key: key)
            recording = line
            let box = textTarget(line, target, model)
            voice.done = { [weak self, weak line] in
                if let line { self?.settled(line) }
            }
            if voice.begin(model, start: 0, end: 0, target: box) {
                voice.toHold()
            } else {
                recording = nil
                held?.message = voice.pill.map { L($0.text) } ?? L("语音还没准备好，松手打字")
            }
        }
    }

    private func textTarget(_ line: HoldRecording, _ target: HoldTarget, _ model: AppModel) -> VoiceTextTarget {
        let item = target.what?.item
        let record = item.flatMap { model.desk.record($0.key) }
        let name = item.flatMap { model.row(of: $0.key)?.name } ?? ""
        let title = [name, record?.thing, item?.title].compactMap { $0 }.first { !$0.isEmpty } ?? target.name
        let text = Binding<String>(get: { [weak line] in line?.spoken ?? "" }, set: { [weak self, weak line] words in
            guard let line else { return }
            line.spoken = words
            self?.changed(line)
        })
        return VoiceTextTarget(text: text, title: title, folder: record?.folder ?? "") { [weak self, weak line] in
            guard let self, let line, let model = self.model, self.sameOwner(model),
                  model.scope == line.key.scope, model.device?.id == line.key.device else { return nil }
            if self.recording === line || self.finding === line { return line.key }
            return self.proposed === line && line.matches(model.sayBox) ? line.key : nil
        }
    }

    func move(_ point: CGPoint) {
        guard var item = held, item.phase == .speaking else { return }
        let distance = hypot(point.x - item.start.x, point.y - item.start.y)
        let index = distance > 30 ? plan(for: item).slot(at: point) : nil
        let next = index.map { item.choices[$0] }
        guard next != item.choice else { return }
        item.choice = next
        held = item
        feedback.selectionChanged()
    }

    func release(interrupted: Bool = false) {
        guard let item = held else { return }
        guard let model, sameOwner(model) else { dismiss(); return }
        if item.phase == .menu {
            if interrupted { dismiss() }
            return
        }
        let words = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if interrupted {
            guard !words.isEmpty else { dismiss(); return }
        }
        if item.choice == .drop {
            dismiss()
            if !words.isEmpty { show(L("没发")) }
        } else if item.choice == .type || (recording == nil && simulated == nil && !item.denied) {
            dismiss()
            typed = HeldWords(target: item.target.what, text: words)
        } else if !words.isEmpty {
            recording?.input.finish()
            // A recognizer without a live request may have placed its final words synchronously.
            let final = recording?.spoken.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            send(final.isEmpty ? words : final, item, model)
        // A lift before 0.6 seconds is for the menu. Noise in the room is no reason to wait.
        } else if Date().timeIntervalSince(began) >= 0.6, levels.filter({ $0 > 0.25 }).count >= 3 {
            holding = nil
            held?.phase = .waiting
            recording?.input.finish()
            guard held?.phase == .waiting else { return }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
                guard let self, self.held?.phase == .waiting, !Task.isCancelled else { return }
                if item.hasMenu {
                    self.stopListening()
                    self.holding = item.target.id
                    self.held?.phase = .menu
                } else {
                    self.dismiss()
                    self.show(L("没听清"))
                }
            }
        } else {
            stopListening()
            if item.hasMenu {
                held?.phase = .menu
            } else {
                end()
                // On a bar that is a tap, on another assistant the keyboard for it. Anywhere else nothing was meant (design §6.4).
                if item.target.isBar || item.destination != item.target.what { typed = HeldWords(target: item.destination, text: "") }
            }
        }
    }

    /// The last computer chunk can arrive before the final transcript is placed.
    func heardWhileWaiting() {
        guard let item = held, item.phase == .waiting, let model, sameOwner(model) else { return }
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { send(text, item, model) }
    }

    private func send(_ text: String, _ item: Held, _ model: AppModel) {
        let line = recording
        let open = line?.input.pending == true
        line?.last = text
        if let search = item.target.heard {
            if open {
                finding = line
                line?.search = search
            }
            search(text)
        } else if let to = item.destination {
            let box = model.sayBox
            let previous = box.words?.id
            box.propose(to, text, open: open, wait: !background)
            if box.words?.id != previous { line?.proposal = box.words?.id }
            proposed = (open && line?.matches(box) == true) ? line : nil
        }
        end()
    }

    private func changed(_ line: HoldRecording) {
        if recording === line {
            heardWhileWaiting()
            return
        }
        guard let model, sameOwner(model) else { return }
        let text = line.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != line.last else { return }
        line.last = text
        if finding === line {
            line.search?(text)
        } else if proposed === line && line.matches(model.sayBox) {
            model.sayBox.improve(text)
        }
    }

    private func settled(_ line: HoldRecording) {
        if finding === line { finding = nil }
        if proposed === line {
            if let model, sameOwner(model), line.matches(model.sayBox) { model.sayBox.settle() }
            proposed = nil
        }
    }

    private func stopListening() {
        timer?.cancel()
        timer = nil
        simulated = nil
        let input = recording?.input
        recording = nil
        input?.cancel()
    }

    private func end() {
        timer?.cancel()
        timer = nil
        simulated = nil
        recording = nil
        held = nil
        holding = nil
        busy = false
    }

    func dismiss() {
        guard held != nil else { return }
        stopListening()
        end()
    }

    func reset() {
        permission?.cancel()
        owner = nil
        proposed = nil
        finding = nil
        note = nil
        dismiss()
    }

    // MARK: One finger does one thing (design §2.7)

    /// The finger stayed where it came down. For the small menu, which stands while [busy] is still true.
    var stayed: Bool { !spent }

    func fingerDown() {
        touched = true
        spent = false
    }

    /// Wherever the finger on the glass is lifted now, that is no tap any more.
    func spend() { spent = true }

    func fingerUp() {
        touched = false
        lifted = Date()
    }

    /// Another page has just come under the finger: for a moment taps were still meant for the one before.
    func hush() { hushed = Date() }

    /// Nothing is held or pulled aside, and nothing was until this very lift. For what a movement does; a tap asks [tapsAllowed].
    var free: Bool { !busy && Date().timeIntervalSince(ended) > 0.3 }

    /// The lift that ends a hold, a pull or a scroll is not a tap on what lies under it. A button may hear of that lift late, near the
    /// lower edge up to three quarters of a second on iOS 27; every new finger starts afresh, so the long wait costs nothing.
    var tapsAllowed: Bool {
        guard free, Date().timeIntervalSince(hushed) > DeskAnswers.deaf else { return false }
        return !spent || (!touched && Date().timeIntervalSince(lifted) > 1)
    }

    /// [action] unless the tap was the end of something else.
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
