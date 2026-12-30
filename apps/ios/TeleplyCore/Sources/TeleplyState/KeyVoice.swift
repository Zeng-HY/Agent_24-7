import Foundation
import Observation
import TeleplyIsland
import TeleplyModel

/// The microphone of the system key: 16 kHz, one channel.
public protocol KeyEar: AnyObject {
    /// Throws when the system does not give it.
    func open() throws
    /// What came since the last time.
    func read() -> [Int16]
    /// A call, an alarm or another app took it.
    var taken: Bool { get }
    func close()
}

/// Makes out the words. It may come late: it then gets everything from the first moment.
public protocol KeyListener: AnyObject {
    /// It knows who listens for this computer and takes sound.
    var ready: Bool { get }
    /// All understood so far.
    var words: String { get }
    /// After [finish]: the words are all that was said, nobody ran out of time over them. Better ones may still come.
    var whole: Bool { get }
    /// Nothing more comes.
    var done: Bool { get }
    /// Why there are no words, in the phone's language.
    var trouble: String? { get }
    func hear(_ samples: [Int16])
    func finish()
    func drop()
}

/// What the system key needs of the phone.
public protocol KeyParts: AnyObject {
    /// The app is on screen, also under Control Center.
    var inFront: Bool { get }
    /// Nil: nobody was asked yet.
    var microphone: Bool? { get }
    func askMicrophone() async -> Bool
    /// The phone can make out words by itself.
    var recogniser: Bool { get }
    /// A page of the app listens already. One that does so until it is told to stop has said all now.
    func elsewhere() -> Bool
    func ear() -> any KeyEar
    func listener(_ model: AppModel, phoneOnly: Bool) -> any KeyListener
    /// The system lets the app show a card on the Dynamic Island and the lock screen.
    var cards: Bool { get }
    /// [swiped]: somebody has taken it off the lock screen. The newest one is the one on the island.
    func show(_ session: String, _ state: VoiceCardState, swiped: @escaping @MainActor () -> Void) throws
    /// [aloud]: the phone draws attention to it.
    func update(_ session: String, _ state: VoiceCardState, aloud: Bool)
    /// [state]: what stays on the lock screen for ten minutes; nil: nothing does.
    func end(_ session: String, _ state: VoiceCardState?)
    /// The recording has really begun.
    func feel()
    /// Some time to finish while the app is not in front; what it returns gives the time back.
    func hold(_ expired: @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void
    /// The version of the system and of the app.
    var system: String { get }
    /// The phone reads its screen aloud (VoiceOver).
    var readsAloud: Bool { get }
    /// A sentence of the computer in the phone's language, as far as the app knows it.
    func localized(_ sentence: String) -> String
}

/// 语音提问, the system key, from the press to the answer of the computer: one press to speak, the next to send. It works from wherever
/// somebody is and leaves the page they read alone. The capsule in the app and the card of the system show [ask].
@Observable
public final class KeyVoice {
    public enum Answer: Equatable, Sendable {
        case done
        /// Only the app in front can go on from here.
        case front
    }

    /// One sentence that goes by itself.
    public struct Hint: Equatable, Identifiable, Sendable {
        public let id = UUID()
        public let text: String
        /// The question it tells of ([follow]); a tap leads there.
        public let about: String?
    }

    /// Where the words of a question are now.
    public enum Trace: Equatable, Sendable {
        /// In the draft of a new conversation with this assistant.
        case draft(String)
        /// On their way, or turned down: [NewChatJobs.current].
        case request(String)
        /// Nothing is said yet: the question begins once somebody has opened the app.
        case begin
    }

    /// Set as the app starts.
    @ObservationIgnored public weak var model: AppModel?
    public private(set) var ask: KeyAsk?
    public private(set) var hint: Hint?
    @ObservationIgnored let parts: any KeyParts
    @ObservationIgnored let defaults: UserDefaults
    /// How long the words stand on screen before they go out, in seconds.
    @ObservationIgnored public var countdown = 3.0
    /// Whoever makes out the words may take so long to be there, from the press on, in seconds.
    @ObservationIgnored var arrival = 8.0
    @ObservationIgnored private var last: ContinuousClock.Instant?
    /// The microphone was refused behind another app.
    @ObservationIgnored private var refusal: ContinuousClock.Instant?
    /// What became of the last few, for a card that is tapped later.
    @ObservationIgnored private var traces: [(session: String, trace: Trace)] = []

    public init(_ parts: any KeyParts, defaults: UserDefaults = .standard) {
        self.parts = parts
        self.defaults = defaults
    }

    /// The key. It comes back once the first sound is there, or it is clear that none comes.
    public func press() async -> Answer {
        let now = ContinuousClock.now
        let press = VoiceKey.press(on: ask?.phase, since: last.map { now - $0 } ?? .seconds(60))
        guard press != .ignore else { return .done }
        last = now
        switch press {
        case .finish: ask?.stop(.pressed)
        case .sendNow: ask?.sendNow()
        case .begin: return await begin()
        case .ignore: break
        }
        return .done
    }

    /// The app has come to the front for a press that it could not answer from behind.
    public func goOn() async -> Answer {
        // Another press may have begun something meanwhile.
        guard VoiceKey.press(on: ask?.phase, since: .seconds(60)) == .begin else { return .done }
        last = .now
        return await begin()
    }

    private func begin() async -> Answer {
        guard let model, !parts.elsewhere() else { return .done }
        let front = parts.inFront
        if parts.microphone != true {
            guard front else { return .front }
            var allowed = false
            if parts.microphone == nil { allowed = await parts.askMicrophone() }
            guard allowed else {
                say(Labels.pick("没有麦克风权限：到 设置 → 遥应 里打开", english: "No microphone access: turn it on in Settings → Teleply"))
                return .done
            }
            guard ask?.phase.listening != true else { return .done }
        }
        let way = model.voiceWay
        if way == .signedOut || way == .noComputer {
            guard front else { return .front }
            say(way == .signedOut ? Labels.pick("先登录，再说话", english: "Sign in first")
                : Labels.pick("先选一台电脑，再说话", english: "Choose a computer first"))
            return .done
        }
        guard front || parts.cards && behind.worthTrying else { return .front }
        if !front { model.wakeBehind() }
        if model.voiceWay == .away { model.findComputer() }
        // One that waits for the question on screen to go has not been read yet.
        if ask == nil { hint = nil }
        ask?.leave()
        let next = KeyAsk(self, model)
        ask = next
        guard next.open(card: !front) else {
            next.vanish()
            return refused(front)
        }
        while next.phase == .preparing, ask === next { await Self.rest(.milliseconds(30)) }
        if next.heard {
            if !front {
                behind = VoiceKey.Behind(system: parts.system)
            } else if let refusal, .now - refusal < .seconds(30) {
                behind.refused(on: parts.system, at: Date().timeIntervalSince1970)
            }
            refusal = nil
            return .done
        }
        return next.ended == .noSound ? refused(front) : .done
    }

    /// A pause that a cancelled task keeps too. The system may give up a press at any time, and a loop that waits for something would then
    /// go round without rest on the main thread.
    public static func rest(_ time: Duration) async {
        await Task { try? await Task.sleep(for: time) }.value
    }

    /// Behind another app it only counts as the system's own doing once the app in front does get the microphone: a call that goes on
    /// keeps it from everybody.
    private func refused(_ front: Bool) -> Answer {
        guard !front else {
            refusal = nil
            say(Labels.pick("没拿到麦克风，再按一次试试", english: "The microphone didn’t open. Press again to retry."))
            return .done
        }
        refusal = .now
        return .front
    }

    private static let behindKey = "teleply.voice.behind"

    /// What this phone is known to allow while the app is not in front.
    private var behind: VoiceKey.Behind {
        get {
            let kept = defaults.data(forKey: Self.behindKey).flatMap { try? JSONDecoder().decode(VoiceKey.Behind.self, from: $0) }
            return (kept ?? VoiceKey.Behind(system: parts.system)).known(on: parts.system, at: Date().timeIntervalSince1970)
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.behindKey) }
    }

    /// It waits for the app to be in front and for the question on screen to go.
    public func say(_ text: String, about session: String? = nil) {
        let next = Hint(text: text, about: session)
        hint = next
        Task {
            while hint == next, ask != nil || !parts.inFront { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(session == nil ? 2.8 : 5))
            if hint == next { hint = nil }
        }
    }

    /// Words that waited on this phone stand in the draft of a new conversation with [app] now.
    public func placed(_ app: String) {
        let session = UUID().uuidString
        note(session, .draft(app))
        say(Labels.pick("上次没发出的话，放在新对话里了", english: "Your unsent words are in a new conversation"), about: session)
    }

    /// ✓ says that the computer has the words. When it then makes no conversation of them, that is said too.
    func attend(_ done: KeyAsk) {
        let session = done.id, errand = done.errand
        Task {
            switch await errand.follow(for: .seconds(20)) {
            case .refused(let why), .unsure(let why): if parts.inFront, !errand.onScreen { say(parts.localized(why), about: session) }
            case .sent, .kept: break
            }
        }
    }

    /// The gold button of the card. An old card never begins anything.
    public func finish(_ session: String) {
        guard let ask, ask.id == session else { return parts.end(session, nil) }
        ask.stop(.pressed)
    }

    /// The gold button again while the words stand on screen: they go out now.
    public func send(_ session: String) {
        if let ask, ask.id == session { ask.sendNow() }
    }

    /// ✕, on the card and in the app: the words go.
    public func cancel(_ session: String) {
        guard let ask, ask.id == session else { return parts.end(session, nil) }
        ask.drop()
    }

    /// 改一下: the words go into the draft of a new conversation ([follow]), and nothing goes out by itself.
    public func change(_ session: String) async -> Bool {
        guard let ask, ask.id == session, ask.phase == .counting else { return false }
        ask.vanish()
        guard case .kept(let place) = await ask.errand.keep(ask.words, because: "") else { return false }
        guard let app = ask.errand.key?.app else {
            say(place)
            return false
        }
        note(session, .draft(app))
        return true
    }

    /// Only the app in front could go on, and it could not come there by itself. A card says so; a tap on it opens the app, and there
    /// the question begins.
    public func stranded() {
        let phone = parts, session = UUID().uuidString
        let state = VoiceCardState(phase: .failed, since: Date(), note: Labels.pick("点一下，打开遥应说", english: "Tap to ask in Teleply"))
        guard phone.cards, (try? phone.show(session, state, swiped: {})) != nil else { return }
        note(session, .begin)
        phone.update(session, state, aloud: true)
        // The app sleeps again as soon as the press is over, and the card would stay for hours.
        let release = phone.hold { phone.end(session, nil) }
        Task {
            try? await Task.sleep(for: .seconds(8))
            phone.end(session, nil)
            release()
        }
    }

    /// The app left the screen. Without a card nobody would see that it still listens.
    public func left() {
        if let ask, ask.phase.listening, !ask.carded { ask.stop(.interrupted) }
    }

    /// Somebody else has signed in, or nobody: nothing of what was said stays.
    public func forget() { ask?.vanish() }

    func clear(_ done: KeyAsk) {
        if ask === done { ask = nil }
    }

    func note(_ session: String, _ trace: Trace) {
        traces = Array((traces.filter { $0.session != session } + [(session, trace)]).suffix(4))
    }

    /// Somebody follows a question to where its words are now, from the capsule or from its card. Nil: nothing is known of it any more.
    public func follow(_ session: String) -> Trace? {
        if let ask, ask.id == session, ask.phase.over { ask.vanish() }
        if hint?.about == session { hint = nil }
        let trace = traces.first { $0.session == session }?.trace
        // An old card never begins anything a second time.
        if trace == .begin { traces.removeAll { $0.session == session } }
        return trace
    }
}

/// One question, from the press to its end.
@Observable
public final class KeyAsk: Identifiable {
    public let id = UUID().uuidString
    public private(set) var phase = VoicePhase.preparing
    /// When the first sound came.
    public private(set) var since = Date()
    /// How loud it was, the newest last.
    public private(set) var levels: [Float] = []
    public private(set) var words = ""
    /// Why it did not go out.
    public private(set) var note: String?
    /// When it goes out by itself.
    public private(set) var until: Date?
    /// How long it stands on screen before that, in seconds.
    public private(set) var span = 3.0
    public let errand: KeyErrand

    static let shownLevels = 40

    @ObservationIgnored private let voice: KeyVoice
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let ear: any KeyEar
    @ObservationIgnored private var listener: (any KeyListener)?
    @ObservationIgnored private var watch = VoiceKey.Watch()
    @ObservationIgnored private var all: [Int16] = []
    /// How much of [all] the listener has.
    @ObservationIgnored private var given = 0
    @ObservationIgnored private var understood = 0
    @ObservationIgnored private var began = ContinuousClock.now
    @ObservationIgnored private var beat = ContinuousClock.now
    @ObservationIgnored private(set) var ended: VoiceKey.End?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var grant: (@MainActor () -> Void)?
    /// Another question has taken its place on screen.
    @ObservationIgnored private var gone = false
    /// A card shows it, on the island and on the lock screen.
    @ObservationIgnored private(set) var carded = false

    private var parts: any KeyParts { voice.parts }
    var heard: Bool { watch.heard }

    init(_ voice: KeyVoice, _ model: AppModel) {
        self.voice = voice
        self.model = model
        ear = voice.parts.ear()
        errand = KeyErrand(model)
    }

    // MARK: Listening

    /// [card]: the system stops a recording behind another app that has no card.
    func open(card: Bool) -> Bool {
        if parts.cards {
            do {
                try parts.show(id, state) { [weak self] in self?.swiped() }
                carded = true
            } catch {
                if card { return false }
            }
        }
        do { try ear.open() } catch { return false }
        began = .now
        beat = .now + .seconds(10)
        watch = VoiceKey.Watch(began: began)
        errand.prepare()
        work = Task { await listen() }
        return true
    }

    private func listen() async {
        while ended == nil, !Task.isCancelled {
            take()
            if phase == .preparing, watch.heard {
                phase = .recording
                since = Date()
                parts.feel()
                card()
            }
            if ear.taken {
                stop(.interrupted)
            } else if deaf {
                stop(.deaf)
            } else if let end = watch.end() {
                stop(end)
            } else if ContinuousClock.now >= beat {
                card()
            }
            guard ended == nil else { return }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }

    /// The computer leaves the listening to the phone, and nobody has allowed the phone to do it.
    private var deaf: Bool { listener?.done == true && listener?.trouble != nil && !parts.recogniser }

    /// The card is off the lock screen. With another app in front nobody would see any more that it still listens.
    private func swiped() {
        carded = false
        if !parts.inFront { stop(.interrupted) }
    }

    private func take() {
        let fresh = ear.read()
        if !fresh.isEmpty {
            all += fresh
            watch.feed(fresh)
            levels.append(voiceLevel(fresh))
            if levels.count > Self.shownLevels { levels.removeFirst(levels.count - Self.shownLevels) }
        }
        pass()
    }

    /// Whoever makes out the words comes as soon as the app knows its computer, and gets everything from the first moment.
    private func pass() {
        if listener == nil, let model, model.hasComputer { listener = parts.listener(model, phoneOnly: false) }
        guard let listener, listener.ready else { return }
        if given < all.count {
            listener.hear(Array(all[given...]))
            given = all.count
        }
        let count = listener.words.count
        if count > understood { watch.words() }
        understood = max(understood, count)
    }

    func stop(_ end: VoiceKey.End) {
        guard ended == nil, phase.listening else { return }
        ended = end
        // The microphone has kept the app going so far. The rest needs time of its own.
        grant = parts.hold { [weak self] in self?.expired() }
        take()
        ear.close()
        switch end {
        case .dropped, .noSound: vanish()
        case .deaf: over(.failed, listener?.trouble)
        case .nothing: over(.failed, Labels.pick("没听到说话", english: "Nothing was said"), quiet: true)
        case .pressed, .silence, .limit, .stalled, .interrupted:
            guard all.count >= voiceRate / 2, watch.heard else {
                return over(.failed, Labels.pick("太短了，没听到", english: "Too short"), quiet: true)
            }
            phase = .reading
            card()
            work = Task { await read(end) }
        }
    }

    func drop() {
        if phase.listening { stop(.dropped) } else if phase != .sending { vanish() }
    }

    // MARK: Reading and sending

    private func read(_ end: VoiceKey.End) async {
        let stopped = ContinuousClock.now
        let (text, whole) = await understand(stopped)
        guard !Task.isCancelled else { return }
        guard !text.isEmpty else {
            return over(.failed, listener?.trouble ?? Labels.pick("没听清", english: "Couldn’t make it out"))
        }
        words = text
        // From here on they outlive the app.
        errand.hold(text)
        // Half a question is not sent.
        let cause: String? = end.keeps ? Self.cause(end) : whole ? nil : Labels.pick("没听全", english: "Not all of it was caught")
        if let cause { return settle(await errand.keep(text, because: cause)) }
        // Nobody sees the words of a question that another one has taken the place of.
        if parts.inFront, !gone { await count() }
        guard !Task.isCancelled else { return }
        until = nil
        phase = .sending
        card()
        // Behind another app the system gives half a minute for all of it, the card included.
        let latest = stopped + .seconds(21)
        var outcome = await errand.send(text, within: parts.inFront ? .seconds(15) : min(.seconds(12), max(.seconds(4), latest - .now)))
        if outcome == .sent, !parts.inFront { outcome = await errand.follow(for: max(.seconds(1), latest - .now)) }
        guard !Task.isCancelled else { return }
        settle(outcome)
        if outcome == .sent, parts.inFront { voice.attend(self) }
    }

    /// The words, and whether they are all that was said.
    private func understand(_ stopped: ContinuousClock.Instant) async -> (text: String, whole: Bool) {
        let late = max(stopped + .seconds(2), began + .seconds(voice.arrival))
        while listener?.ready != true, model?.voiceWay == .open, ContinuousClock.now < late, !Task.isCancelled {
            pass()
            try? await Task.sleep(for: .milliseconds(50))
        }
        var first = (text: "", whole: false)
        if let listener, listener.ready {
            pass()
            first = await words(from: listener, until: parts.inFront ? .now + .seconds(20) : stopped + .seconds(10))
            if first.whole || Task.isCancelled { return first }
        }
        // Nobody else made out all of it: the phone's own recogniser hears it once more, from the first moment.
        guard parts.recogniser, let model, !Task.isCancelled else { return first }
        listener?.drop()
        let phone = parts.listener(model, phoneOnly: true)
        listener = phone
        given = 0
        let ready = max(stopped + .seconds(12), .now + .seconds(2))
        while !phone.ready, ContinuousClock.now < ready, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        guard phone.ready else { return first }
        pass()
        // It is quicker than speech, but it has all of it before it. Behind another app the system gives half a minute for everything.
        let length = Double(all.count) / Double(voiceRate)
        let latest = parts.inFront ? .now + .seconds(min(70, 10 + length / 2)) : max(stopped + .seconds(19), .now + .seconds(3))
        let second = await words(from: phone, until: latest)
        return second.whole || second.text.count > first.text.count ? second : first
    }

    /// Waits until [latest] for all that was said. Once that is there, better words get a few seconds more.
    private func words(from listener: any KeyListener, until latest: ContinuousClock.Instant) async -> (text: String, whole: Bool) {
        var latest = latest, there = false
        listener.finish()
        while !listener.done, ContinuousClock.now < latest, !Task.isCancelled {
            if listener.whole, !there {
                there = true
                latest = min(latest, .now + .seconds(8))
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let text = listener.words.trimmingCharacters(in: .whitespacesAndNewlines), whole = listener.whole
        if !listener.done { listener.drop() }
        return (text, whole && !text.isEmpty)
    }

    /// The words stand on screen for three seconds first. Leaving the app does not take them back.
    private func count() async {
        span = voice.countdown
        // They are read aloud first, and then somebody has to find the button.
        if parts.readsAloud { span = max(span, min(60, 8 + spoken)) }
        phase = .counting
        until = Date() + span
        while let until, until > Date(), parts.inFront, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// About how long it takes to read the words aloud, in seconds.
    private var spoken: Double { words.unicodeScalars.reduce(0) { $0 + ($1.value < 0x2E80 ? 0.07 : 0.25) } }

    func sendNow() {
        if phase == .counting { until = Date() }
    }

    private static func cause(_ end: VoiceKey.End) -> String {
        switch end {
        case .silence: Labels.pick("一分钟没有声音", english: "Silent for a minute")
        case .limit: Labels.pick("说满五分钟了", english: "Five minutes is the limit")
        default: Labels.pick("录音断了", english: "The recording broke off")
        }
    }

    private func settle(_ outcome: KeyErrand.Outcome) {
        if let request = errand.request {
            voice.note(id, .request(request))
        } else if case .kept = outcome, let app = errand.key?.app {
            voice.note(id, .draft(app))
        }
        switch outcome {
        case .sent: over(.sent)
        case .unsure(let why), .refused(let why): over(.failed, parts.localized(why))
        case .kept(let why): over(.kept, why)
        }
    }

    // MARK: The end

    /// [quiet]: nothing is lost, so nobody has to hear of it.
    private func over(_ phase: VoicePhase, _ note: String? = nil, quiet: Bool = false) {
        self.phase = phase
        self.note = note
        until = nil
        let done = quiet || phase == .sent || parts.inFront
        // Another question is on screen, or nothing is. What did not go out is said as soon as there is room for it.
        if !quiet, phase != .sent, let note, gone ? parts.inFront || !carded : !carded && !parts.inFront { voice.say(note, about: id) }
        guard !gone else {
            put(done ? nil : state)
            return release()
        }
        if carded { parts.update(id, state, aloud: !done) }
        work = Task {
            // The island shows it for a moment; what did not go out stays on the lock screen after that.
            try? await Task.sleep(for: phase == .sent ? .seconds(2) : .seconds(3))
            guard !Task.isCancelled else { return }
            put(done ? nil : state)
            release()
            try? await Task.sleep(for: phase == .sent ? .milliseconds(500) : .seconds(3))
            guard !Task.isCancelled else { return }
            voice.clear(self)
        }
    }

    /// Takes the card away; [last] stays on the lock screen for a while.
    private func put(_ last: VoiceCardState?) {
        if carded { parts.end(id, last) }
        carded = false
    }

    /// Another question begins: what is on its way goes on by itself. Its card stays until it is known what became of it.
    func leave() {
        if phase.listening || phase.over { return vanish() }
        gone = true
        sendNow()
        voice.clear(self)
    }

    func vanish() {
        gone = true
        ended = ended ?? .dropped
        work?.cancel()
        ear.close()
        listener?.drop()
        if phase != .sending { errand.cancel() }
        errand.letGo()
        put(nil)
        release()
        voice.clear(self)
    }

    /// The system takes the time back, now. What was understood so far waits on this phone.
    private func expired() {
        defer { release() }
        if phase == .reading || phase == .counting || phase == .sending && errand.request == nil {
            work?.cancel()
            errand.cancel()
            let text = (words.isEmpty ? listener?.words ?? "" : words).trimmingCharacters(in: .whitespacesAndNewlines)
            errand.wait(text)
            phase = text.isEmpty ? .failed : .kept
            note = text.isEmpty ? Labels.pick("没来得及认字", english: "There was no time to transcribe it")
                : Labels.pick("没来得及发，先记在手机上", english: "No time to send it. Kept on this phone.")
            work = Task {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { voice.clear(self) }
            }
        }
        // On its way when the time ran out: nobody can say whether it arrived.
        let unsure = VoiceCardState(phase: .failed, since: since, note: VoiceCardWords.lost(phase))
        put(phase == .sent ? nil : phase == .sending ? unsure : state)
    }

    private func release() {
        grant?()
        grant = nil
    }

    private var state: VoiceCardState { VoiceCardState(phase: phase, since: since, note: note) }

    private func card() {
        beat = .now + .seconds(10)
        if carded { parts.update(id, state, aloud: false) }
    }
}
