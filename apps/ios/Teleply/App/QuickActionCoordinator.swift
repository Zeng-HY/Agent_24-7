import SwiftUI
import TeleplyModel
import TeleplyState

/// Carries out what a system key, the Action button or Siri asked for (ControlHandoff). It waits for the app and for what is over in a
/// moment, puts away what only lies on top, and says why when neither helps. 语音提问 does not come through here (KeyVoice): it leaves
/// the page alone.
@Observable
final class QuickActionCoordinator {
    static let shared = QuickActionCoordinator()

    struct Tasks: Identifiable {
        let id = UUID()
        let action: String
    }

    /// Known as the app starts, the two below with its window.
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored weak var chrome: Chrome?
    @ObservationIgnored weak var incoming: IncomingMedia?
    /// 待处理 or 进行中; 继续对话 while the last conversation has to be looked for.
    var tasks: Tasks?

    @ObservationIgnored private var handoff = ControlHandoff()
    @ObservationIgnored private var walking = false
    /// Nothing is looked at before that: a page that was told to go needs a moment to begin.
    @ObservationIgnored private var rest = ContinuousClock.now
    @ObservationIgnored private var sending: ContinuousClock.Instant?
    /// Where a spoken question is that somebody follows: the assistant whose draft holds its words, or its first message.
    @ObservationIgnored private var target: String?

    /// To the words of a spoken question, from its capsule or its card.
    func follow(_ session: String) {
        switch KeyVoice.shared.follow(session) {
        case .draft(let app): submit("newChat", for: app)
        case .request(let request): submit("place", for: request)
        case .begin: Task { await KeyVoice.shared.goOn() }
        case nil: break
        }
    }

    func submit(_ action: String, for target: String? = nil) {
        let before = handoff.pending?.id
        handoff.submit(action)
        guard let request = handoff.pending else { return }
        if request.id != before { self.target = target }
        guard !walking else { return }
        walking = true
        Task {
            while let age = handoff.age() {
                if let model, let request = handoff.pending, ContinuousClock.now >= rest { step(model, request, age) }
                try? await Task.sleep(for: .milliseconds(60))
            }
            walking = false
        }
    }

    func cancel() {
        handoff.cancel()
        tasks = nil
    }

    private func step(_ model: AppModel, _ request: ControlHandoff.Request, _ age: Duration) {
        let workspace = model.workspace, covers = PageCovers()
        let panel = workspace.pane == "new" || model.pendingNew?.switching == true
        // An input goes into the panel that stands already: only what lies over that is in its way.
        let over = panel && chrome?.settings != true && tasks == nil ? 1 : 0
        let base = request.isInput ? over : 0
        if tasks?.action == request.action, covers.count == 1 {
            handoff.cancel()
            return
        }
        var stage = ControlStage()
        stage.active = UIApplication.shared.applicationState == .active
        stage.entrance = model.entrance
        stage.moving = covers.moving || chrome?.newMoves == true
        // 语音提问 listens from the press on, a moment before it has the microphone.
        stage.recording = VoiceCapture.taken || KeyVoice.shared.ask?.phase.listening == true
        stage.asking = covers.asks(from: over)
        stage.sending = workspace.busy || workspace.importingAttachments || incoming?.busy == true || model.pendingNew != nil
        // 我的电脑 lies over the list as long as a computer is in use.
        stage.covered = covers.count > base || (panel ? !request.isInput : workspace.pane != nil) || model.screen == .devices
        stage.locked = covers.locked(from: over)
        sending = stage.sending ? sending ?? .now : nil
        switch stage.step(held: sending.map { .now - $0 } ?? .zero) {
        case .wait: break
        case .clear:
            rest = .now + .milliseconds(650)
            clear(model, covers, base: base, panel: panel)
        case .go: go(model, request, age)
        // The page on screen says what is missing.
        case .drop: handoff.cancel()
        case .refuse(let why):
            handoff.cancel()
            // The capsule shows by itself that it listens.
            guard KeyVoice.shared.ask?.phase.listening != true else { return }
            KeyVoice.shared.say(why == .recording ? Labels.pick("正在录音", english: "Recording")
                                : Labels.pick("先完成现在这一步", english: "Finish this step first"))
        }
    }

    private func clear(_ model: AppModel, _ covers: PageCovers, base: Int, panel: Bool) {
        if chrome?.settings == true {
            chrome?.settings = false
        } else if tasks != nil {
            tasks = nil
        } else if base == 0, panel || model.workspace.pane != nil {
            // The panel keeps its draft; a file, a picture or 本轮差异 goes back to its conversation.
            model.workspace.close()
            model.consumeNew()
        } else if covers.count > base {
            covers.putAway(from: base)
        } else {
            model.back()
        }
    }

    private func go(_ model: AppModel, _ request: ControlHandoff.Request, _ age: Duration) {
        switch request.action {
        case "resume":
            chrome?.closeDrawer()
            if !model.resumeLast() {
                // At the start the list is still being read, and the conversation is known a moment later.
                guard !model.busy || age > .seconds(6) else { return }
                tasks = Tasks(action: request.action)
            }
        case "pending", "running":
            tasks = Tasks(action: request.action)
        case "place":
            chrome?.closeDrawer()
            // Opened meanwhile, it is a conversation like any other.
            if let target, let job = model.jobs.current(target) { model.openJob(job) }
        default:
            chrome?.newEntry = request.action == "camera" ? .camera : request.action == "photos" ? .photos : .write
            if model.workspace.pane != "new" {
                chrome?.newFromBox = model.screen == .chats && chrome?.drawer == false
                model.startNew(app: target)
            } else if let target {
                model.switchNewSource(to: target)
            }
        }
        handoff.cancel()
    }

    #if DEBUG
    /// How a walk presses a system key: with a signal from its process to this one, so that nothing on screen changes by the press itself.
    /// "share" is none: the system's share sheet comes up with sample recordings, as it would in 语音备忘录.
    func hearWalks() {
        for action in ControlHandoff.actions.union(["voice", "share"]) {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, walkPressed, (walkSignal + action) as CFString,
                                            nil, .deliverImmediately)
        }
    }

    fileprivate func pressed(_ action: String) {
        switch action {
        case "voice": Task { await KeyVoice.shared.press() }
        case "share": ShareWalk.begin()
        default: submit(action)
        }
    }
    #endif
}

#if DEBUG
private nonisolated let walkSignal = "com.pocketagentdesk.teleply.key."

private nonisolated func walkPressed(_: CFNotificationCenter?, _: UnsafeMutableRawPointer?, _ name: CFNotificationName?, _: UnsafeRawPointer?,
                                     _: CFDictionary?) {
    guard let name else { return }
    let action = String((name.rawValue as String).dropFirst(walkSignal.count))
    Task { @MainActor in QuickActionCoordinator.shared.pressed(action) }
}
#endif

struct QuickActionHost: ViewModifier {
    let model: AppModel
    let chrome: Chrome
    let incoming: IncomingMedia
    @Environment(\.scenePhase) private var phase
    @State private var controls = QuickActionCoordinator.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $controls.tasks) { QuickTaskSheet(model: model, action: $0.action) }
            .onAppear {
                controls.chrome = chrome
                controls.incoming = incoming
            }
            // A camera that was asked for does not open by itself when somebody comes back much later.
            .onChange(of: phase) { if phase == .background { chrome.newEntry = nil } }
    }
}
