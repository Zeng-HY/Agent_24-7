import AVFoundation
import Speech
import SwiftUI
import TeleplyModel
import TeleplyState

/// 录音后自动整理 (设置 → 语音输入): on unless turned off; kept on this phone (web voice-ui.js).
enum VoiceSettings {
    static var tidy: Bool {
        get { UserDefaults.standard.object(forKey: "teleply.voice.tidy") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "teleply.voice.tidy") }
    }
}

/// The microphone, 16 kHz mono 16-bit for the computer's recogniser, and the raw buffers for the phone's own. Runs
/// on the audio thread: what it hands over goes to the main actor by the callers' own hop.
nonisolated final class VoiceCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()

    func start(samples: @escaping @Sendable ([Int16]) -> Void, buffers: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(voiceRate), channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else { throw ReadFailure("没拿到麦克风") }
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
            buffers?(buffer)
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / format.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var given = false
            var failure: NSError?
            converter.convert(to: out, error: &failure) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return buffer
            }
            guard failure == nil, let channel = out.int16ChannelData, out.frameLength > 0 else { return }
            samples(Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength))))
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// A line above the box about voice, with one thing to do: 换云端识别, 撤销, 填到这里.
struct VoicePill: Equatable {
    let text: String
    var action: String?
    var error = false
    var hideAfter: Duration = .zero
    let serial = UUID()

    static func == (a: VoicePill, b: VoicePill) -> Bool { a.serial == b.serial }
}

/// Voice input (spec 4.3; web voice-ui.js; Android PcVoice). Through the computer: while you talk, a quarter second
/// of audio goes to its recogniser at a time and the words show in the card as they come; ✓ (or letting go after
/// holding) puts them where the cursor was, and with 录音后自动整理 the computer then tidies them, which 撤销 undoes.
/// When the computer loses the recording, all of it goes to its cloud recogniser instead. A computer with voice
/// turned off leaves the phone's own recogniser; one that can only transcribe (no recogniser of its own) lets the
/// phone show its own words while the whole recording goes to the computer, whose transcript then replaces them.
@Observable
final class VoiceInput {
    enum Mode { case idle, press, hold, recording, finishing }

    private(set) var mode = Mode.idle
    private(set) var heard = ""
    private(set) var partial = ""
    private(set) var seconds = 0
    var cancelArmed = false
    var pill: VoicePill?
    private(set) var levels: [Float] = []
    /// How the computer in use does voice (handoff iOS 语音 §2.1); nil until asked.
    private(set) var route: VoiceRoute?
    var active: Bool { mode != .idle }

    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var pillAction: (() -> Void)?
    /// When the computer's voice was last asked about (a recording over a minute later asks again).
    @ObservationIgnored private var lastAsked: Date?

    /// One recording: where its words go, and what was said.
    private final class Session {
        let model: AppModel
        let chat: ChatKey
        let app: String
        let title: String
        let folder: String
        var start: Int
        var end: Int
        let route: VoiceRoute
        /// The box as it was when the recording began, to tell whether its cursor still means the same place.
        let draft: String
        var all: [Int16] = []
        var queue: [Int16] = []
        var sid: String?
        var local = true
        var stopping = false
        var dropped = false
        var capturing = false
        let capture = VoiceCapture()
        var sender: Task<Void, Never>?
        /// The computer transcribing the whole recording after the phone's own words (phoneThenComputer).
        var transcript: Task<Void, Never>?
        /// That request's answer: its reply, or no reply with [off] (404, its voice is off). nil: not answered.
        var transcriptAnswer: (reply: JSONValue?, off: Bool)?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var recognition: SFSpeechRecognitionTask?
        /// What the phone's recogniser heard, every stretch of it: after a pause it starts afresh.
        var stretches = HeardStretches()

        init(model: AppModel, chat: ChatKey, start: Int, end: Int, route: VoiceRoute) {
            self.model = model
            self.chat = chat
            app = chat.app
            title = model.chat?.title ?? ""
            folder = model.chat?.folder ?? ""
            self.start = start
            self.end = end
            self.route = route
            draft = model.conversation.draft
        }
    }

    /// Asks once per computer how its voice goes; until it answers, nothing is known and the microphone is off.
    func check(_ model: AppModel) async {
        route = nil
        let id = model.device?.id
        lastAsked = Date()
        let next = await model.voiceRoute()
        guard model.device?.id == id else { return }
        route = next
    }

    /// Asks again without clearing what is known: the recording starting now keeps the old answer, the next one uses
    /// this. Called when a recording starts over a minute after the last answer and when the app comes back.
    func refresh(_ model: AppModel) {
        lastAsked = Date()
        Task { [weak self] in
            let next = await model.voiceRoute(force: true)
            self?.route = next
        }
    }

    func runPill() {
        let action = pillAction
        pill = nil
        pillAction = nil
        action?()
    }

    private func show(_ text: String, action: String? = nil, error: Bool = false, hideAfter: Duration = .zero, run: (() -> Void)? = nil) {
        pill = VoicePill(text: text, action: action, error: error, hideAfter: hideAfter)
        pillAction = run
    }

    // MARK: Recording

    /// Starts listening for [model]'s open conversation; [start]…[end] is the cursor or selection, in characters.
    func begin(_ model: AppModel, start: Int, end: Int) {
        guard !active, !busy, let chat = model.conversation.key, let route = route else { return }
        let s = Session(model: model, chat: chat, start: start, end: end, route: route)
        session = s
        mode = .press
        heard = ""
        partial = ""
        seconds = 0
        levels = []
        cancelArmed = false
        pill = nil
        // This recording goes with the answer known now; one over a minute old is asked again for the next.
        if let lastAsked, Date().timeIntervalSince(lastAsked) > 60 { refresh(model) }
        switch route {
        case .phone:
            startPhone(s, notice: true)
        case .phoneThenComputer:
            startPhone(s, notice: false)
        case .computer:
            // The computer starts listening while the phone does; without it, the cloud gets the whole recording.
            Task { [weak self] in
                do {
                    let started = try await model.voiceCall("voice/stream/start", query: [("tidy", VoiceSettings.tidy ? "1" : "0")])
                    let sid = started["sid"].string()
                    s.sid = sid.isEmpty ? nil : sid
                    if s.sid == nil {
                        s.local = false
                    } else if self?.session === s {
                        self?.send(s)
                    } else {
                        self?.cancelOnComputer(s)
                    }
                } catch {
                    s.local = false
                }
            }
            startCapture(s, buffers: nil)
        }
    }

    /// A short tap: it keeps listening until ✓.
    func toTap() { if mode == .press { mode = .recording } }
    func toHold() { if mode == .press { mode = .hold } }

    private func startCapture(_ s: Session, buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        do {
            try s.capture.start(samples: { [weak self] samples in
                Task { @MainActor in self?.feed(s, samples) }
            }, buffers: buffers)
            s.capturing = true
        } catch {
            drop(s)
            show("没拿到麦克风，可以继续打字", error: true, hideAfter: .seconds(6))
        }
    }

    private func feed(_ s: Session, _ samples: [Int16]) {
        guard session === s, !s.stopping else { return }
        s.all += samples
        if s.route == .computer { s.queue += samples }
        levels.append(voiceLevel(samples))
        if levels.count > 160 { levels.removeFirst(levels.count - 160) }
        seconds = s.all.count / voiceRate
        if s.all.count >= 300 * voiceRate { finish() }
    }

    /// Pieces go to the computer one request at a time; what piles up meanwhile goes in the next one.
    private func send(_ s: Session) {
        s.sender = Task { [weak self] in
            while !Task.isCancelled {
                var piece: [Int16] = []
                if s.queue.count >= 4_000 || s.stopping && !s.queue.isEmpty {
                    piece = Array(s.queue.prefix(9 * voiceRate))
                    s.queue.removeFirst(piece.count)
                }
                if piece.isEmpty {
                    if s.stopping && !s.capturing { break }
                    try? await Task.sleep(for: .milliseconds(60))
                    continue
                }
                do {
                    let reply = try await s.model.voiceCall("voice/stream/chunk", query: [("sid", s.sid)], audio: pcmBytes(piece))
                    if self?.session === s {
                        self?.heard = reply["final"].string()
                        self?.partial = reply["partial"].string()
                    }
                } catch {
                    // The computer lost this recording: the cloud gets all of it at the end.
                    s.local = false
                    break
                }
            }
        }
    }

    /// ✓, or letting go after holding: the words go where the cursor was.
    func finish() {
        guard let s = session, mode != .finishing, mode != .idle else { return }
        s.stopping = true
        mode = .finishing
        busy = true
        s.capture.stop()
        s.capturing = false
        if s.route != .computer {
            if s.route == .phoneThenComputer, s.all.count >= voiceRate / 2 {
                // The whole recording starts on its way at once, while the phone says its last words.
                s.transcript = transcribe(s)
            }
            finishPhone(s)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            if s.all.count < voiceRate / 2 {
                self.cancelOnComputer(s)
                self.end()
                self.show("太短了，没听到", hideAfter: .seconds(2))
                return
            }
            do {
                var text = ""
                var raw = ""
                var tidied = false
                var source = "local"
                if s.local, s.sid != nil { await s.sender?.value }
                if s.local, let sid = s.sid {
                    text = try await s.model.voiceCall("voice/stream/end", query: [("sid", sid)])["text"].string()
                } else {
                    source = "cloud"
                    let reply = try await s.model.voiceCall("voice", query: self.query(s), audio: wavBytes(s.all), type: "audio/wav")
                    text = reply["text"].string()
                    raw = reply["raw"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                    tidied = reply["tidied"].bool()
                }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.end()
                if text.isEmpty {
                    if source == "local" {
                        self.show("没听清", action: "换云端识别", hideAfter: .seconds(7)) { [weak self] in self?.cloudAgain(s) }
                    } else {
                        self.show("没听清", hideAfter: .seconds(4))
                    }
                    return
                }
                self.place(s, text, raw: raw, tidied: tidied, cloud: source == "cloud")
            } catch {
                self.end()
                self.show("没转成文字", action: s.all.isEmpty ? nil : "换云端识别", error: true, hideAfter: .seconds(10)) { [weak self] in self?.cloudAgain(s) }
            }
        }
    }

    /// ✕ or sliding up: the recording goes; the computer is told to drop it.
    func cancel() {
        guard let s = session else { return }
        drop(s)
        cancelOnComputer(s)
    }

    private func drop(_ s: Session) {
        s.stopping = true
        s.dropped = true
        if s.capturing { s.capture.stop() }
        s.capturing = false
        s.sender?.cancel()
        s.transcript?.cancel()
        s.recognition?.cancel()
        end()
        session = nil
    }

    private func end() {
        mode = .idle
        heard = ""
        partial = ""
        levels = []
        cancelArmed = false
    }

    private func cancelOnComputer(_ s: Session) {
        guard let sid = s.sid else { return }
        Task { _ = try? await s.model.voiceCall("voice/stream/cancel", query: [("sid", sid)]) }
    }

    private func query(_ s: Session) -> [(String, String?)] {
        [("tidy", VoiceSettings.tidy ? "1" : "0"), ("app", s.app), ("title", String(s.title.prefix(120))), ("folder", String(s.folder.prefix(120)))]
    }

    // MARK: The words in the draft

    @discardableResult
    private func place(_ s: Session, _ text: String, raw: String, tidied: Bool, cloud: Bool) -> VoicePlacement? {
        let chat = s.model.conversation
        if chat.key != s.chat {
            show("对话已经换了", action: "填到这里", hideAfter: .seconds(12)) {
                if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
            }
            return nil
        }
        guard let placed = chat.insertVoice(s.chat, text, start: s.start, end: s.end) else { return nil }
        if cloud {
            if tidied && !raw.isEmpty && raw != text {
                tidiedPill(s, VoicePlacement(at: placed.at, text: placed.text, raw: raw, draft: placed.draft))
            } else {
                pill = nil
            }
            return placed
        }
        if VoiceSettings.tidy && s.route == .computer { tidyIn(s, placed) }
        return placed
    }

    /// Where the words go when the phone heard none: the cursor's place when the box is still as it was, else the end.
    private func placeTranscript(_ s: Session, text: String, raw: String) {
        let chat = s.model.conversation
        let same = chat.draft == s.draft
        let before = chat.draft
        let start = same ? min(max(0, s.start), before.count) : before.count
        let end = same ? min(max(start, s.end), before.count) : before.count
        guard let placed = chat.insertVoice(s.chat, text, start: start, end: end) else { return }
        // A recording going on meanwhile moves along with the words put before it.
        if let current = session, current !== s,
           let moved = rangeAfterSwap(start: current.start, end: current.end, swappedAt: start, removed: 0,
                                      inserted: chat.draft.count - before.count) {
            current.start = moved.start
            current.end = moved.end
        }
        finishTranscript(s, placed: placed, raw: raw, undo: nil)
    }

    /// The transcript replaces the phone's own words, when the box still holds them.
    private func replacePhoneWords(_ s: Session, _ placed: VoicePlacement, text: String, raw: String) {
        let chat = s.model.conversation
        guard let wanted = swapDictation(chat.draft, placed, with: text) else {
            wordsChanged(s, text: text)
            return
        }
        // A recording going on meanwhile: its place moves by the change, or the swap falls over its words and waits.
        var moved: (start: Int, end: Int)?
        if let current = session, current !== s {
            guard let next = rangeAfterSwap(start: current.start, end: current.end, swappedAt: wanted.at,
                                            removed: placed.text.count, inserted: text.count) else { return }
            moved = next
        }
        guard let swapped = chat.swapVoice(s.chat, placed, with: text) else {
            wordsChanged(s, text: text)
            return
        }
        if let moved, let current = session, current !== s {
            current.start = moved.start
            current.end = moved.end
        }
        finishTranscript(s, placed: swapped, raw: raw, undo: placed.text)
    }

    /// 填到末尾: the words the phone put in were changed or are gone, so the transcript goes to the end instead.
    private func wordsChanged(_ s: Session, text: String) {
        guard !active else { return }
        show("输入框改过了，转写没换上", action: "填到末尾", hideAfter: .seconds(8)) {
            let chat = s.model.conversation
            if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
        }
    }

    /// The transcript is in the box: 整理 next when that is on, otherwise say it replaced the phone's words.
    private func finishTranscript(_ s: Session, placed: VoicePlacement, raw: String, undo: String?) {
        // Another recording owns the card: the swap still stands, but no message (and 整理 would be dropped).
        guard !active else { return }
        if VoiceSettings.tidy {
            tidyIn(s, VoicePlacement(at: placed.at, text: placed.text, raw: raw, draft: placed.draft))
        } else if let undo {
            show("已换成电脑转写", action: "撤销", hideAfter: .seconds(5)) {
                _ = s.model.conversation.swapVoice(s.chat, placed, with: undo)
            }
        } else {
            pill = nil
        }
    }

    // MARK: The computer's transcript, after the phone's words

    /// The whole recording to the computer's cloud recogniser with tidy=0: the transcript stays as it was said, and
    /// 整理 is a step of its own afterwards (so its 撤销 goes back to the transcript).
    private func transcribe(_ s: Session) -> Task<Void, Never> {
        s.transcriptAnswer = nil
        return Task {
            do {
                let reply = try await s.model.voiceCall("voice", query: [("tidy", "0"), ("app", s.app),
                                                                         ("title", String(s.title.prefix(120))),
                                                                         ("folder", String(s.folder.prefix(120)))],
                                                        audio: wavBytes(s.all), type: "audio/wav")
                s.transcriptAnswer = (reply: reply, off: false)
            } catch let failure as ServiceFailure where failure.status == 404 {
                s.transcriptAnswer = (reply: nil, off: true)
            } catch {
                // No answer: the phone's words stay, and 重试 sends the same recording again.
            }
        }
    }

    /// Waits for that transcript once the phone's words are in the box ([placed], when it heard any).
    private func waitForTranscript(_ s: Session, placed: VoicePlacement?) {
        guard let request = s.transcript else {
            if placed == nil { show("没听清", hideAfter: .seconds(4)) }
            return
        }
        if !active { show("电脑转写中…") }
        Task { [weak self] in
            await request.value
            guard let self, !s.dropped else { return }
            self.applyTranscript(s, placed: placed)
        }
    }

    /// 重试: the same recording, sent again.
    private func retryTranscript(_ s: Session, placed: VoicePlacement?) {
        s.transcript = transcribe(s)
        waitForTranscript(s, placed: placed)
    }

    private func applyTranscript(_ s: Session, placed: VoicePlacement?) {
        // Asked again meanwhile and found without voice: the phone's words stay, and nothing more is said.
        if route == VoiceRoute.phone { return }
        guard let answer = s.transcriptAnswer else {
            transcriptFailed(s, placed: placed)
            return
        }
        if answer.off {
            s.model.forgetVoiceRoute(s.route)
            route = VoiceRoute.phone
            if placed == nil, !active { show("没听清", hideAfter: .seconds(4)) }
            return
        }
        guard let reply = answer.reply else { return }
        let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            if !active { show(placed == nil ? "没听清" : "电脑没听清，保留 iPhone 的识别", hideAfter: .seconds(4)) }
            return
        }
        let said = reply["raw"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = said.isEmpty ? text : said
        let chat = s.model.conversation
        guard chat.key == s.chat else {
            if !active {
                show("对话已经换了", action: "填到这里", hideAfter: .seconds(12)) {
                    if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
                }
            }
            return
        }
        guard let placed else {
            placeTranscript(s, text: text, raw: raw)
            return
        }
        guard placed.text != text else {
            // The same words: nothing to swap, but 整理 may still tidy them.
            finishTranscript(s, placed: placed, raw: raw, undo: nil)
            return
        }
        replacePhoneWords(s, placed, text: text, raw: raw)
    }

    /// The request came back with nothing: the phone's words stay, with 重试 for the same recording.
    private func transcriptFailed(_ s: Session, placed: VoicePlacement?) {
        guard !active else { return }
        let text = placed == nil ? "没转成文字" : "电脑转写没成功，保留 iPhone 的识别"
        show(text, action: "重试", error: true, hideAfter: .seconds(8)) { [weak self] in
            self?.retryTranscript(s, placed: placed)
        }
    }

    private func tidyIn(_ s: Session, _ placed: VoicePlacement) {
        show("整理中…")
        Task { [weak self] in
            do {
                let draft = Array(s.model.conversation.draft)
                let upTo = min(placed.at, draft.count)
                let existing = String(draft[max(0, upTo - 400)..<upTo])
                let reply = try await s.model.deviceCall("voice/tidy", body: ["text": .string(placed.raw), "app": .string(s.app), "title": .string(s.title),
                                                                             "folder": .string(s.folder), "existing": .string(existing)])
                guard let self, !self.active else { return }
                let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != placed.text, let swapped = s.model.conversation.swapVoice(s.chat, placed, with: text) else {
                    self.pill = nil
                    return
                }
                self.tidiedPill(s, VoicePlacement(at: swapped.at, text: swapped.text, raw: placed.raw, draft: swapped.draft))
            } catch {
                guard let self, !self.active else { return }
                self.show("整理没成功，保留原话", error: true, hideAfter: .milliseconds(3_500))
            }
        }
    }

    private func tidiedPill(_ s: Session, _ placed: VoicePlacement) {
        show("已整理", action: "撤销", hideAfter: .seconds(5)) {
            _ = s.model.conversation.swapVoice(s.chat, placed, with: placed.raw)
        }
    }

    /// The phone still has the recording: the computer's cloud recogniser tries it.
    private func cloudAgain(_ s: Session) {
        guard !busy, !active else { return }
        busy = true
        show("云端识别中…")
        Task { [weak self] in
            defer { self?.busy = false }
            do {
                let reply = try await s.model.voiceCall("voice", query: self?.query(s) ?? [], audio: wavBytes(s.all), type: "audio/wav")
                guard let self else { return }
                let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    self.show("云端也没听清", hideAfter: .seconds(4))
                    return
                }
                let chat = s.model.conversation
                guard chat.key == s.chat, let placed = chat.insertVoice(s.chat, text, start: chat.draft.count) else {
                    self.show("对话已经换了", hideAfter: .seconds(4))
                    return
                }
                let raw = reply["raw"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                if reply["tidied"].bool() && !raw.isEmpty && raw != text {
                    self.tidiedPill(s, VoicePlacement(at: placed.at, text: placed.text, raw: raw, draft: placed.draft))
                } else {
                    self.pill = nil
                }
            } catch {
                self?.show("云端识别没成功", error: true, hideAfter: .seconds(5))
            }
        }
    }

    // MARK: The phone's own recogniser (the computer's voice is off, or only transcribes)

    private func startPhone(_ s: Session, notice: Bool) {
        if SFSpeechRecognizer.authorizationStatus() == .authorized,
           let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            s.request = request
            // The recogniser answers on a queue of its own: only plain values cross to the main actor. With the words go
            // whether the answer closes a stretch (it carries metadata) and when its words start and end, so that a
            // fresh start after a pause is told from a revision (HeardStretches).
            s.recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let closes = result?.speechRecognitionMetadata != nil
                let segments = result?.bestTranscription.segments ?? []
                let startsAt = segments.first?.timestamp ?? 0
                let endsAt = segments.last.map { $0.timestamp + $0.duration } ?? 0
                let done = result?.isFinal == true || error != nil
                Task { @MainActor in self?.heardOnPhone(s, text: text, closes: closes, start: startsAt, end: endsAt, done: done) }
            }
            if notice {
                show(L(recognizer.supportsOnDeviceRecognition ? "这台电脑没开语音，用 iPhone 自带的识别" : "这台电脑没开语音，用 iPhone 自带的识别（可能联网）"))
            }
            // The request takes audio from any thread (Speech framework).
            nonisolated(unsafe) let feed = request
            startCapture(s) { buffer in feed.append(buffer) }
            return
        }
        // No words from the phone are coming; the recording is not lost where the computer can transcribe it.
        if s.route == .phone {
            drop(s)
            show("iPhone 的语音识别现在用不了，可以继续打字", error: true, hideAfter: .seconds(6))
            return
        }
        startCapture(s)
    }

    /// Each answer replaces only its own stretch; the stretches before a pause stay, shown as settled words.
    private func heardOnPhone(_ s: Session, text: String?, closes: Bool, start: Double, end: Double, done: Bool) {
        guard session === s else { return }
        if let text {
            s.stretches.take(text, closes: closes, start: start, end: end)
            if mode != .finishing {
                heard = s.stretches.settled
                partial = String(s.stretches.text.dropFirst(heard.count))
            }
        }
        if done && mode == .finishing { settlePhone(s) }
    }

    private func finishPhone(_ s: Session) {
        guard let request = s.request else {
            // No phone's words are coming (its recogniser was unavailable): settle at once for the computer's.
            settlePhone(s)
            return
        }
        request.endAudio()
        // The recogniser says its last word shortly after the audio ends; it gets two seconds.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if let self, self.session === s, self.mode == .finishing { self.settlePhone(s) }
        }
    }

    private func settlePhone(_ s: Session) {
        guard session === s else { return }
        session = nil
        busy = false
        let text = s.stretches.text
        s.recognition?.cancel()
        end()
        if s.route == .phoneThenComputer {
            // The phone's words go in at once; the computer's transcript replaces them when it comes.
            let placed: VoicePlacement? = text.isEmpty ? nil : place(s, text, raw: text, tidied: false, cloud: false)
            waitForTranscript(s, placed: placed)
            return
        }
        if text.isEmpty {
            show("没听清", hideAfter: .seconds(4))
            return
        }
        pill = nil
        place(s, text, raw: text, tidied: false, cloud: false)
    }
}

/// What has been heard so far, in the card in place of the text box (web .rec-text): the settled words, then the
/// guess in grey.
struct VoiceLive: View {
    let voice: VoiceInput

    var body: some View {
        ScrollView {
            Group {
                if voice.heard.isEmpty && voice.partial.isEmpty {
                    Text(L(voice.mode == .finishing ? "正在出字…" : "正在听…"))
                        .foregroundStyle(Palette.muted)
                } else {
                    Text("\(Text(voice.heard).foregroundStyle(Palette.ink))\(Text(voice.partial).foregroundStyle(Palette.muted))")
                }
            }
            .bodyFont()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .frame(minHeight: 28, maxHeight: 180)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityLabel(Text(voice.heard + voice.partial))
    }
}

/// ✕, the sound wave and the time while recording (web .rec-bar); holding says 松开放入 · 上滑取消.
struct VoiceBar: View {
    let voice: VoiceInput

    var body: some View {
        HStack(spacing: 4) {
            if voice.mode == .recording {
                Button(action: voice.cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("不要这段录音"))
            } else {
                Spacer().frame(width: 8)
            }
            Canvas { context, size in
                let step: CGFloat = 5
                let bar: CGFloat = 3
                let shown = voice.levels.suffix(Int(size.width / step))
                let faint = voice.cancelArmed || voice.mode == .finishing ? 0.35 : 1
                var x = size.width - CGFloat(shown.count) * step
                for level in shown {
                    let height = max(3, CGFloat(level) * size.height)
                    let rect = CGRect(x: x, y: (size.height - height) / 2, width: bar, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Palette.ink.opacity((0.35 + 0.65 * min(1, Double(level) * 1.6)) * faint)))
                    x += step
                }
                var dot = size.width - CGFloat(shown.count) * step - step
                while dot >= 0 {
                    context.fill(Path(CGRect(x: dot, y: size.height / 2 - 1, width: bar, height: 2)), with: .color(Palette.ink.opacity(0.25 * faint)))
                    dot -= step
                }
            }
            .frame(height: 28)
            .accessibilityHidden(true)
            Text(String(format: "%d:%02d", voice.seconds / 60, voice.seconds % 60))
                .scaledFont(13, relativeTo: .footnote)
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 6)
            if voice.mode == .hold {
                Text(L(voice.cancelArmed ? "松开取消" : "松开放入 · 上滑取消"))
                    .captionFont()
                    .foregroundStyle(voice.cancelArmed ? Palette.danger : Palette.muted)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 44)
    }
}

/// The microphone (web voice-ui.js): tap to talk as long as you like and tap ✓; or hold, talk, let go to keep the
/// words, slide up and let go to drop them. Leaving the app ends the recording and keeps what was said; leaving the
/// conversation drops it.
struct MicButton: View {
    let model: AppModel
    let voice: VoiceInput
    /// Where the cursor or selection is now, in characters.
    let cursor: () -> (Int, Int)
    @State private var touching = false
    /// This touch started the recording (a later tap on ✓ ends it instead).
    @State private var startedByTouch = false
    @State private var holding: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let enabled = model.conversation.ready && voice.route != nil
        ZStack {
            Circle().fill(fill)
            switch voice.mode {
            case .finishing:
                ProgressView().tint(Palette.muted)
            case .recording:
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.page)
            default:
                Image(systemName: "mic")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(voice.mode == .idle ? Palette.muted.opacity(enabled ? 1 : 0.35) : .white)
            }
        }
        .frame(width: 40, height: 40)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .gesture(press)
        .allowsHitTesting(enabled)
        .sensoryFeedback(.impact(weight: .medium), trigger: voice.mode == .press)
        .accessibilityElement()
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            switch voice.mode {
            case .idle: if enabled { start(tap: true) }
            case .recording: voice.finish()
            default: break
            }
        }
        .task(id: model.device?.id) { await voice.check(model) }
        .onChange(of: scenePhase) {
            if scenePhase == .background && voice.active { voice.finish() }
            // Back in the app, the computer's voice may have been turned on or off meanwhile.
            if scenePhase == .active && voice.route != nil { voice.refresh(model) }
        }
        .onChange(of: model.conversation.key) { if voice.active { voice.cancel() } }
        .onDisappear { if voice.active { voice.cancel() } }
    }

    private var label: String {
        switch voice.mode {
        case .idle: return "语音输入"
        case .recording: return "完成，把文字放进输入框"
        case .finishing: return "正在出字"
        default: return "松开放进输入框"
        }
    }

    private var fill: Color {
        switch voice.mode {
        case .recording: return Palette.ink
        case .press, .hold: return Palette.danger
        default: return .clear
        }
    }

    /// Down starts listening; up within 0.35 s keeps listening until ✓, later up keeps the words (or drops them
    /// when slid up 70 pt). A touch on ✓ ends a recording a tap started.
    private var press: some Gesture {
        // In the window's space: the card moves when the keyboard goes, which must not read as sliding up.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                if !touching {
                    touching = true
                    startedByTouch = voice.mode == .idle
                    if startedByTouch {
                        start(tap: false)
                        holding = Task {
                            try? await Task.sleep(for: .milliseconds(350))
                            if !Task.isCancelled { voice.toHold() }
                        }
                    }
                }
                if voice.mode == .hold { voice.cancelArmed = value.translation.height < -70 }
            }
            .onEnded { _ in
                touching = false
                holding?.cancel()
                holding = nil
                if startedByTouch {
                    switch voice.mode {
                    case .press: voice.toTap()
                    case .hold: if voice.cancelArmed { voice.cancel() } else { voice.finish() }
                    default: break
                    }
                } else if voice.mode == .recording {
                    voice.finish()
                }
                startedByTouch = false
            }
    }

    /// Listening needs the microphone, and the phone's recogniser its own permission. The computer's own recogniser
    /// needs neither Speech; the iPhone-then-computer way goes on without Speech, only the computer then transcribes.
    private func start(tap: Bool) {
        guard let route = voice.route else { return }
        let phoneOnly = route == .phone
        let speech = route != .computer
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            if speech && SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                Task {
                    _ = await requestSpeech()
                    if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized { return }
                    begin(tap: true)
                }
                return
            }
            if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized {
                model.workspace.error = "没有语音识别权限：到 设置 → 遥应 里打开语音识别；可以继续打字。"
                return
            }
            begin(tap: tap)
        case .undetermined:
            Task {
                guard await AVAudioApplication.requestRecordPermission() else {
                    model.workspace.error = "没有麦克风权限：到 设置 → 遥应 里打开麦克风；可以继续打字。"
                    return
                }
                if speech && SFSpeechRecognizer.authorizationStatus() == .notDetermined { _ = await requestSpeech() }
                if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized { return }
                begin(tap: true)
            }
        default:
            model.workspace.error = "没有麦克风权限：到 设置 → 遥应 里打开麦克风；可以继续打字。"
        }
    }

    private func begin(tap: Bool) {
        let (start, end) = cursor()
        voice.begin(model, start: start, end: end)
        if tap { voice.toTap() }
    }

    private func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { (done: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in done.resume(returning: status) }
        }
    }
}
