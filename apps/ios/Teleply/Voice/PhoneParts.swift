import AVFAudio
import Speech
import SwiftUI
import TeleplyIsland
import TeleplyModel
import TeleplyState
import UIKit
import os

extension KeyVoice {
    /// The one voice key of the app: the system's intents, the capsule and the card all go by it.
    static let shared = KeyVoice(PhoneParts())
}

/// What the voice key uses of the real phone: its microphone, whoever makes out words, and the cards of the system.
final class PhoneParts: KeyParts {
    private let shelf = VoiceCards()

    /// Control Center and a question of the system lie over the app without sending it away.
    var inFront: Bool { UIApplication.shared.applicationState != .background }

    /// Nil also while nobody was asked about speech recognition: the phone's own recogniser is the last resort without a network.
    var microphone: Bool? {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: SFSpeechRecognizer.authorizationStatus() == .notDetermined && LaunchOptions.fakeVoice == nil ? nil : true
        case .undetermined: LaunchOptions.fakeVoice == nil ? nil : true
        default: false
        }
    }

    func askMicrophone() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { @Sendable _ in reply.resume() }
            }
        }
        return true
    }

    var recogniser: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    func elsewhere() -> Bool {
        // A box whose words are being made out has let go of the microphone.
        if let box = VoiceInput.speaking, box.active, box.mode != .finishing {
            // It listens until ✓: the key is that ✓. A finger that still holds something lets go by itself.
            if box.mode == .recording { box.finish() }
            return true
        }
        return VoiceCapture.taken
    }

    func ear() -> any KeyEar {
        #if DEBUG
        if LaunchOptions.fakeVoice != nil { return SampleEar() }
        #endif
        return PhoneEar()
    }

    func listener(_ model: AppModel, phoneOnly: Bool) -> any KeyListener {
        #if DEBUG
        if let words = LaunchOptions.fakeVoice { return SampleListener(words) }
        #endif
        return PhoneListener(model, phoneOnly: phoneOnly)
    }

    var cards: Bool { shelf.allowed }
    func show(_ session: String, _ state: VoiceCardState, swiped: @escaping @MainActor () -> Void) throws {
        try shelf.show(session, state, swiped: swiped)
        trace(state)
    }
    func update(_ session: String, _ state: VoiceCardState, aloud: Bool) {
        shelf.update(session, state, aloud: aloud)
        trace(state)
    }
    func end(_ session: String, _ state: VoiceCardState?) {
        shelf.end(session, state)
        trace(state)
    }

    /// For the walk that presses the key behind another app: there nothing on screen tells it where the question stands.
    private func trace(_ state: VoiceCardState?) {
        #if DEBUG
        Stalls.note("VOICE \(Date().timeIntervalSince1970) \(state?.phase.rawValue ?? "gone")")
        #endif
    }

    func feel() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }

    func hold(_ expired: @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void { BackgroundTime.begin(expired) }

    var system: String {
        ProcessInfo.processInfo.operatingSystemVersionString + "|" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
    }

    var readsAloud: Bool { UIAccessibility.isVoiceOverRunning }
    func localized(_ sentence: String) -> String { said(sentence) }
}

/// The microphone itself.
private final class PhoneEar: KeyEar {
    /// Filled on the audio thread, emptied on the main one.
    private nonisolated final class Heard: Sendable {
        private let samples = OSAllocatedUnfairLock<[Int16]>(initialState: [])
        func add(_ more: [Int16]) { samples.withLock { $0 += more } }
        func take() -> [Int16] {
            samples.withLock { all in
                defer { all = [] }
                return all
            }
        }
    }

    private let capture = VoiceCapture()
    private let heard = Heard()

    var taken: Bool { capture.taken }

    func open() throws {
        let heard = heard
        _ = try capture.start(samples: { heard.add($0) }, key: true)
    }

    func read() -> [Int16] { heard.take() }
    func close() { capture.stop() }
}

/// Makes out the words the way every box of the app does, through the computer, the cloud or this phone, only without a box: they are
/// written into a line of its own.
private final class PhoneListener: KeyListener {
    private let voice = VoiceInput()
    private var line = ""
    private var gone = false
    private var refused = false
    private(set) var ready = false

    init(_ model: AppModel, phoneOnly: Bool) {
        Task { [weak self] in await self?.begin(model, phoneOnly) }
    }

    private func begin(_ model: AppModel, _ phoneOnly: Bool) async {
        if !phoneOnly { await voice.check(model) }
        // The phone alone needs no computer.
        guard !gone, phoneOnly || model.device != nil else { return }
        let key = ChatKey(scope: model.scope, device: model.device?.id ?? "", app: model.newApp(model.app), chat: "@new")
        let text = Binding<String>(get: { [weak self] in self?.line ?? "" }, set: { [weak self] in self?.line = $0 })
        let target = VoiceTextTarget(text: text, title: "", folder: "", currentKey: { key })
        refused = !voice.begin(model, start: 0, end: 0, target: target, fed: true, phoneOnly: phoneOnly)
        voice.toTap()
        ready = true
    }

    var words: String { voice.active ? voice.heard + voice.partial : line }
    var whole: Bool { !voice.active && !line.isEmpty && !voice.cut }
    var done: Bool { refused || ready && (!voice.pending || voice.stranded) }

    var trouble: String? {
        if refused, SFSpeechRecognizer.authorizationStatus() != .authorized {
            return Labels.pick("没有语音识别权限：到 设置 → 遥应 里打开", english: "No speech recognition access: turn it on in Settings → Teleply")
        }
        return refused || voice.pill?.error == true ? Labels.pick("没转成文字", english: "Couldn’t transcribe it") : nil
    }

    func hear(_ samples: [Int16]) { voice.hear(samples) }
    func finish() { voice.finish() }

    func drop() {
        gone = true
        voice.cancel()
    }
}

#if DEBUG
/// -TeleplyFakeVoice: somebody speaks, with little pauses, whatever the simulator hears.
private final class SampleEar: KeyEar {
    private var began: ContinuousClock.Instant?
    private var given = 0
    /// No microphone keeps the app awake here while another one is in front.
    private var awake: (@MainActor () -> Void)?
    let taken = false

    func open() {
        began = .now
        given = 0
        awake = BackgroundTime.begin {}
    }

    func read() -> [Int16] {
        guard let began else { return [] }
        let due = Int((ContinuousClock.now - began) / .milliseconds(1)) * voiceRate / 1_000
        defer { given = due }
        return (given..<max(given, due)).map { index in
            let time = Double(index) / Double(voiceRate)
            return Int16(9_000 * abs(sin(time * 5.1) * sin(time * 1.3)) * sin(Double(index) * 0.13)) | 1
        }
    }

    func close() {
        began = nil
        awake?()
        awake = nil
    }
}

private final class SampleListener: KeyListener {
    private let text: String
    private var heard = 0
    let ready = true
    private(set) var done = false
    var whole: Bool { done }
    let trouble: String? = nil

    init(_ text: String) { self.text = text }

    var words: String { done ? text : String(text.prefix(heard * 6 / voiceRate)) }
    func hear(_ samples: [Int16]) { heard += samples.count }

    func finish() {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            done = true
        }
    }

    func drop() {}
}
#endif
