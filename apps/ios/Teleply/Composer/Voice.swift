import AudioToolbox
import os
import AVFoundation
import Speech
import SwiftUI
import TeleplyDemo
import TeleplyModel
import TeleplyState

/// 录音后自动整理 (设置 → 语音输入): on unless turned off; kept on this phone (web voice-ui.js).
enum VoiceSettings {
    static var tidy: Bool {
        get { UserDefaults.standard.object(forKey: "teleply.voice.tidy") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "teleply.voice.tidy") }
    }

    /// The iPhone's own recogniser's language: it follows what Pro last heard (zh-CN or en-US), and the phone's own before that.
    static var phoneLanguage: String {
        get {
            let first = Locale.preferredLanguages.first?.hasPrefix("en") == true ? "en-US" : "zh-CN"
            return (UserDefaults.standard.string(forKey: "teleply.voice.phoneLanguage") ?? first) == "en-US" ? "en-US" : "zh-CN"
        }
        set { UserDefaults.standard.set(newValue == "en-US" ? "en-US" : "zh-CN", forKey: "teleply.voice.phoneLanguage") }
    }
}

/// The microphone, 16 kHz mono 16-bit for the computer's recogniser, and the raw buffers for the phone's own. Runs
/// on the audio thread: what it hands over goes to the main actor by the callers' own hop.
nonisolated final class VoiceCapture: @unchecked Sendable {
    /// Another one after headphones came or went ([renew]).
    private var engine = AVAudioEngine()
    private static let microphone = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private let lease = UUID()
    private var installed = false
    private var watching: [NSObjectProtocol] = []
    private var changing: NSObjectProtocol?
    private let lost = OSAllocatedUnfairLock(initialState: false)

    /// Something in the app listens now.
    static var taken: Bool { microphone.withLock { $0 != nil } }

    /// A call, an alarm or another app took the microphone away. Only known with [key].
    var taken: Bool { lost.withLock { $0 } }

    /// [key]: for the system key. It may begin while another app is in front, which the system allows only to a session that mixes
    /// with others, and it goes on when headphones come or go.
    func start(samples: @escaping @Sendable ([Int16]) -> Void, buffers: (@Sendable (AVAudioPCMBuffer) -> Void)? = nil, mode: AVAudioSession.Mode = .measurement, key: Bool = false) throws -> Int {
        guard Self.microphone.withLock({ owner in
            guard owner == nil else { return false }
            owner = lease
            return true
        }) else { throw ReadFailure("没拿到麦克风") }
        var started = false
        defer { if !started { stop() } }
        let session = AVAudioSession.sharedInstance()
        if key {
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .allowBluetoothA2DP, .defaultToSpeaker])
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
        } else {
            try session.setCategory(.record, mode: mode, options: [.duckOthers])
        }
        try session.setActive(true)
        if key { watch(samples, buffers) }
        let channels = try listen(samples, buffers)
        started = true
        return channels
    }

    private func watch(_ samples: @escaping @Sendable ([Int16]) -> Void, _ buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        let center = NotificationCenter.default, lost = lost
        watching = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue { lost.withLock { $0 = true } }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { _ in
                lost.withLock { $0 = true }
            },
        ]
        watchFormat(samples, buffers)
    }

    /// Headphones came or went: the engine has stopped, and the sound has another format now.
    private func watchFormat(_ samples: @escaping @Sendable ([Int16]) -> Void, _ buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        if let changing { NotificationCenter.default.removeObserver(changing) }
        changing = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.renew(samples, buffers, tries: 6)
        }
    }

    /// A new engine: the old one keeps the old format, and a tap that does not fit the sound ends the app. The system may need a moment
    /// before the other microphone is there.
    private func renew(_ samples: @escaping @Sendable ([Int16]) -> Void, _ buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?, tries: Int) {
        guard Self.microphone.withLock({ $0 == lease }) else { return }
        if installed { engine.inputNode.removeTap(onBus: 0) }
        installed = false
        engine.stop()
        engine = AVAudioEngine()
        watchFormat(samples, buffers)
        do { _ = try listen(samples, buffers) } catch {
            guard tries > 1 else { return lost.withLock { $0 = true } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.renew(samples, buffers, tries: tries - 1) }
        }
    }

    private func listen(_ samples: @escaping @Sendable ([Int16]) -> Void, _ buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?) throws -> Int {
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
        installed = true
        engine.prepare()
        try engine.start()
        return Int(format.channelCount)
    }

    /// [samples] the way the phone's recogniser takes them.
    static func buffer(_ samples: [Int16]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(voiceRate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.int16ChannelData else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel[0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    /// The encoder asks for PCM packets synchronously. All its buffers stay on this worker.
    static func m4a(_ samples: [Int16]) throws -> Data {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: voiceRate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
        guard !samples.isEmpty,
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(voiceRate),
                                      channels: 1, interleaved: false),
              let aac = AVAudioFormat(settings: settings),
              let encoder = AVAudioConverter(from: pcm, to: aac) else { throw URLError(.cannotCreateFile) }
        encoder.bitRate = 32_000
        let output = AVAudioCompressedBuffer(format: aac, packetCapacity: 16,
                                             maximumPacketSize: max(1, encoder.maximumOutputPacketSize))
        let memory = VoiceFileBytes()
        var fileID: AudioFileID?
        var description = encoder.outputFormat.streamDescription.pointee
        if description.mFramesPerPacket == 0 { description.mFramesPerPacket = 1024 }
        let context = Unmanaged.passUnretained(memory).toOpaque()
        try memory.check(AudioFileInitializeWithCallbacks(context, { context, position, count, buffer, actual in
            let store = Unmanaged<VoiceFileBytes>.fromOpaque(context).takeUnretainedValue()
            let length = min(Int(count), max(0, store.data.count - Int(position)))
            if length > 0 {
                store.data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self),
                                     from: Int(position)..<(Int(position) + length))
            }
            actual.pointee = UInt32(length)
            return noErr
        }, { context, position, count, buffer, actual in
            let store = Unmanaged<VoiceFileBytes>.fromOpaque(context).takeUnretainedValue()
            let start = Int(position)
            let end = start + Int(count)
            if end > store.data.count { store.data.count = end }
            let bytes = UnsafeRawBufferPointer(start: buffer, count: Int(count))
            store.data.replaceSubrange(start..<end, with: bytes)
            actual.pointee = count
            return noErr
        }, { context in
            Int64(Unmanaged<VoiceFileBytes>.fromOpaque(context).takeUnretainedValue().data.count)
        }, { context, size in
            Unmanaged<VoiceFileBytes>.fromOpaque(context).takeUnretainedValue().data.count = Int(size)
            return noErr
        }, kAudioFileM4AType, &description, [], &fileID))
        guard let file = fileID else { throw URLError(.cannotCreateFile) }
        defer { if fileID != nil { AudioFileClose(file) } }
        var offset = 0
        var packet: Int64 = 0
        while true {
            var failure: NSError?
            let status = encoder.convert(to: output, error: &failure) { requested, state in
                let count = min(Int(requested), samples.count - offset)
                guard count > 0 else { state.pointee = .endOfStream; return nil }
                guard let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(count)),
                      let channel = input.int16ChannelData else { state.pointee = .noDataNow; return nil }
                input.frameLength = input.frameCapacity
                let start = offset
                samples.withUnsafeBufferPointer { source in
                    channel[0].update(from: source.baseAddress!.advanced(by: start), count: count)
                }
                offset += count
                state.pointee = .haveData
                return input
            }
            if let failure { throw failure }
            var count = output.packetCount
            if count > 0 {
                let expected = count
                try memory.check(AudioFileWritePackets(file, false, output.byteLength, output.packetDescriptions,
                                                       packet, &count, output.data))
                guard count == expected else { throw URLError(.cannotCreateFile) }
                packet += Int64(count)
            }
            if status == .endOfStream { break }
            guard status == .haveData, count > 0 else { throw URLError(.cannotCreateFile) }
        }
        if let cookie = encoder.magicCookie, !cookie.isEmpty {
            try cookie.withUnsafeBytes { bytes in
                try memory.check(AudioFileSetProperty(file, kAudioFilePropertyMagicCookieData,
                                                      UInt32(bytes.count), bytes.baseAddress!))
            }
        }
        let frames = packet * Int64(description.mFramesPerPacket)
        let priming = Int32(encoder.primeInfo.leadingFrames)
        var table = AudioFilePacketTableInfo(mNumberValidFrames: Int64(samples.count), mPrimingFrames: priming,
                                             mRemainderFrames: Int32(max(0, frames - Int64(priming) - Int64(samples.count))))
        try memory.check(AudioFileSetProperty(file, kAudioFilePropertyPacketTableInfo,
                                              UInt32(MemoryLayout.size(ofValue: table)), &table))
        let closed = AudioFileClose(file)
        fileID = nil
        try memory.check(closed)
        return memory.data
    }

    func stop() {
        guard Self.microphone.withLock({ $0 == lease }) else { return }
        defer { Self.microphone.withLock { $0 = nil } }
        for watch in watching { NotificationCenter.default.removeObserver(watch) }
        watching = []
        if let changing { NotificationCenter.default.removeObserver(changing) }
        changing = nil
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Serializes tap appends with replacement or detachment of the active Speech request.
nonisolated final class PhoneFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func replace(with next: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        defer { lock.unlock() }
        request = next
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        request?.append(buffer)
    }
}

/// A ping's answer: written on URLSession's queue, read on the main actor.
nonisolated private final class PongBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?
    func answer(_ ok: Bool) { lock.withLock { value = ok } }
    var answered: Bool? { lock.withLock { value } }
}

/// AudioFile accesses its seekable memory synchronously, only inside one encoder task.
nonisolated private final class VoiceFileBytes {
    var data = Data()

    func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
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

/// A recording keeps its destination, including when the computer returns a second transcript later.
@MainActor
struct VoiceTextTarget {
    let title: String
    let folder: String
    let currentKey: () -> ChatKey?
    let read: () -> String
    private let insert: (ChatKey, String, Int, Int?) -> VoicePlacement?
    private let swap: (ChatKey, VoicePlacement, String) -> VoicePlacement?

    var key: ChatKey? { currentKey() }
    var draft: String { read() }

    init(conversation model: AppModel) {
        let chat = model.conversation
        title = model.chat?.title ?? ""
        folder = model.chat?.folder ?? ""
        currentKey = { chat.key }
        read = { chat.draft }
        insert = { chat.insertVoice($0, $1, start: $2, end: $3) }
        swap = { chat.swapVoice($0, $1, with: $2) }
    }

    init(text: Binding<String>, title: String, folder: String, currentKey: @escaping () -> ChatKey?) {
        self.title = title
        self.folder = folder
        self.currentKey = currentKey
        read = { text.wrappedValue }
        insert = { _, words, start, end in
            let placed = placeDictation(text.wrappedValue, words, start: start, end: end)
            text.wrappedValue = placed.draft
            return placed
        }
        swap = { _, placed, words in
            guard let next = swapDictation(text.wrappedValue, placed, with: words) else { return nil }
            text.wrappedValue = next.draft
            return next
        }
    }

    func insertVoice(_ expected: ChatKey, _ words: String, start: Int, end: Int? = nil) -> VoicePlacement? {
        guard key == expected else { return nil }
        return insert(expected, words, start, end)
    }

    func swapVoice(_ expected: ChatKey, _ placed: VoicePlacement, with words: String) -> VoicePlacement? {
        guard key == expected else { return nil }
        return swap(expected, placed, words)
    }
}

enum VoiceGate: Equatable {
    case open, ask, closed(String)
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
    /// The box that began to listen last. There is one microphone.
    private(set) static weak var speaking: VoiceInput?

    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var pillAction: (() -> Void)?
    /// When the computer's voice was last asked about (a recording over a minute later asks again).
    @ObservationIgnored private var lastAsked: Date?

    // The phone lets go of session before the second transcript arrives.
    @ObservationIgnored private weak var latest: Session?
    private(set) var pending = false
    @ObservationIgnored var done: () -> Void = {}
    /// The phone's recogniser ran out of time over these words: they may not be all. Better ones end that.
    @ObservationIgnored private(set) var cut = false

    /// The line to the cloud is down after ✓, and the phone's own words stand already.
    var stranded: Bool {
        guard pending, let s = latest else { return false }
        return s.settled && s.lostAt != nil && s.placed != nil && s.finalWords == nil
    }

    init() {}

    init(like other: VoiceInput) {
        route = other.route
        lastAsked = other.lastAsked
    }

    private func over(_ s: Session) {
        guard latest === s, pending else { return }
        pending = false
        done()
    }

    private var noMic: String { L("没有麦克风权限：到 设置 → 遥应 里打开麦克风；可以继续打字。") }
    private var noSpeech: String { L("没有语音识别权限：到 设置 → 遥应 里打开语音识别；可以继续打字。") }

    func gate(_ model: AppModel) -> VoiceGate {
        guard let known = route else { return .closed(L("语音还没准备好，松手打字")) }
        let route = model.recordingRoute(known: known)
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            if route != .computer && SFSpeechRecognizer.authorizationStatus() == .notDetermined { return .ask }
            if route == .phone && SFSpeechRecognizer.authorizationStatus() != .authorized { return .closed(noSpeech) }
            return .open
        case .undetermined: return .ask
        default: return .closed(noMic)
        }
    }

    func askPermission(_ model: AppModel) async -> String? {
        guard let known = route else { return L("语音还没准备好，松手打字") }
        let route = model.recordingRoute(known: known)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .undetermined:
            guard await AVAudioApplication.requestRecordPermission() else { return noMic }
        default: return noMic
        }
        if route != .computer && SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { @Sendable _ in reply.resume() }
            }
        }
        return route == .phone && SFSpeechRecognizer.authorizationStatus() != .authorized ? noSpeech : nil
    }

    /// One recording: where its words go, and what was said.
    private final class Session {
        let model: AppModel
        let target: VoiceTextTarget
        /// Whom the words are for. The page of a first message becomes a conversation, maybe in the middle of it.
        var chat: ChatKey
        let app: String
        let title: String
        let folder: String
        let start: Int
        let end: Int
        let route: VoiceRoute
        /// The box as it was when the recording began, to tell whether its cursor still means the same place.
        let draft: String
        var all: [Int16] = []
        var queue: [Int16] = []
        var segmenter = VoiceSegmenter()
        var cloudClosed = false
        var waitingToApply = false
        var progressPill: UUID?
        var chunks: [Task<(Data, Double), Never>] = []
        var maxGainDB = 0.0

        func transcriptionWAV() -> Data {
            let adjusted = voiceGain(all)
            maxGainDB = max(maxGainDB, adjusted.gainDB)
            return wavBytes(adjusted.samples)
        }
        var socket: URLSessionWebSocketTask?
        let pressed = ContinuousClock.now
        var tries = 0
        var passMS = 0
        var connectMS = 0
        var connectionID = UUID()
        var receiver: Task<Void, Never>?
        var deadline: Task<Void, Never>?
        var wake: AsyncStream<Void>.Continuation?
        var parts: [Int: String] = [:]
        var quotaReset = ""
        var cloudError: String?
        var finalWords: String?
        var tidyWords: String?
        var tidyFailed = false
        var settled = false
        var placed: VoicePlacement?
        var applied = false
        var keptPhoneWords = false
        var renewed = false
        /// Each segment's seconds, by seq: a new connection sends the transcribed ones' total with resume.
        var chunkSeconds: [Double] = []
        /// This connection's server takes resume (ready.resume = 1).
        var resumes = false
        /// Connections tried since the last ready (the wait grows with it), and failed or dropped connections in all (stats rc).
        var attempts = 0
        var reconnects = 0
        /// When the connection went down (nil while one is up), and after ✓ when to stop trying and offer 重试.
        var lostAt: ContinuousClock.Instant?
        var giveUpAt: ContinuousClock.Instant?
        var lostPill: UUID?
        var pinger: Task<Void, Never>?
        let wantsTidy = VoiceSettings.tidy
        var sid: String?
        var local = true
        var stopping = false
        var dropped = false
        var capturing = false
        /// Somebody else has the microphone and hands over what it hears ([hear]).
        let fed: Bool
        var buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?
        /// Seconds that came all at once: the phone's recogniser is so far behind.
        var behind = 0.0
        let capture = VoiceCapture()
        var sender: Task<Void, Never>?
        /// The computer transcribing the whole recording after the phone's own words (phoneThenComputer).
        var transcript: Task<Void, Never>?
        /// That request's answer: its reply, or no reply with [off] (404, its voice is off). nil: not answered.
        var transcriptAnswer: (reply: JSONValue?, off: Bool)?
        var request: SFSpeechAudioBufferRecognitionRequest?
        let phoneFeed = PhoneFeed()
        var recognizer: SFSpeechRecognizer?
        var phoneStats = PhoneRecognitionStats()
        var pauseWatch = PauseWatch()
        var taskHeardWords = false
        var emptyInARow = 0
        var recognition: SFSpeechRecognitionTask?
        /// What the phone's recogniser heard, every stretch of it: after a pause it starts afresh.
        var stretches = HeardStretches()

        init(model: AppModel, target: VoiceTextTarget, chat: ChatKey, start: Int, end: Int, route: VoiceRoute, fed: Bool) {
            self.fed = fed
            self.model = model
            self.target = target
            self.chat = chat
            app = chat.app
            title = target.title
            folder = target.folder
            self.start = start
            self.end = end
            self.route = route
            draft = target.draft
        }
    }

    /// Asks once per computer how its voice goes; until it answers, nothing is known and the microphone is off.
    func check(_ model: AppModel) async {
        route = nil
        let id = model.device?.id
        let owner = model.scope
        lastAsked = Date()
        async let terms: Void = refreshTerms(model)
        let next = await model.voiceRoute()
        // On first use give the dictionary a short read alongside route discovery. A disconnected
        // computer must still leave the microphone available for the phone's own recognition.
        if model.voiceDictionary == nil { await terms }
        guard !Task.isCancelled, model.scope == owner, model.device?.id == id else { return }
        route = next
        if next == .cloud { Task { _ = try? await model.obtainVoicePass() } }
        await terms
    }

    private func refreshTerms(_ model: AppModel) async {
        guard model.device?.connectable == true else { return }
        if model.voiceDictionary != nil, let at = model.termReadAt, Date().timeIntervalSince(at) < 600 { return }
        _ = try? await model.loadVoiceDictionary(deadline: 3)
    }

    /// Asks again without clearing what is known: the recording starting now keeps the old answer, the next one uses
    /// this. Called when a recording starts over a minute after the last answer and when the app comes back.
    func refresh(_ model: AppModel) {
        lastAsked = Date()
        Task { [weak self] in
            let id = model.device?.id
            let next = await model.voiceRoute(force: true)
            guard model.device?.id == id else { return }
            self?.route = next
            if next == .cloud { Task { _ = try? await model.obtainVoicePass() } }
            await self?.refreshTerms(model)
        }
    }

    /// The conversation got its own number while somebody speaks to it, or while better words for it are still to come.
    func follow(_ key: ChatKey?) {
        if let key { latest?.chat = key }
    }

    /// What is being said is for another conversation than [key].
    func speaksPast(_ key: ChatKey?) -> Bool { active && latest?.chat != key }

    func leaveDraft() {
        cancel()
        pill = nil
        pillAction = nil
    }

    func permissionError(_ text: String) {
        show(text, error: true, hideAfter: .seconds(6))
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

    /// Starts listening for [model]'s open conversation; [start]…[end] is the cursor or selection, in characters. [fed]: the sound comes
    /// through [hear]. [phoneOnly]: nobody but this phone makes out the words.
    @discardableResult
    func begin(_ model: AppModel, start: Int, end: Int, target custom: VoiceTextTarget? = nil, fed: Bool = false, phoneOnly: Bool = false) -> Bool {
        let target = custom ?? VoiceTextTarget(conversation: model)
        guard !active, !busy, let chat = target.key,
              let route = phoneOnly ? .phone : route.map({ model.recordingRoute(known: $0) }) else { return false }
        pillAction = nil
        let s = Session(model: model, target: target, chat: chat, start: start, end: end, route: route, fed: fed)
        if !fed { Self.speaking = self }
        session = s
        latest = s
        pending = true
        cut = false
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
        case .cloud:
            connectCloud(s)
            startPhone(s, notice: false)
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
        return s.capturing && !s.dropped
    }

    /// A short tap: it keeps listening until ✓.
    func toTap() { if mode == .press { mode = .recording } }
    func toHold() { if mode == .press { mode = .hold } }

    /// What the system key's microphone heard, the first time all that was said before anybody could listen.
    func hear(_ samples: [Int16]) {
        guard let s = session, s.fed, s.capturing, !s.stopping else { return }
        s.behind = max(s.behind, Double(samples.count) / Double(voiceRate))
        for start in stride(from: 0, to: samples.count, by: voiceRate / 4) {
            let piece = Array(samples[start..<min(samples.count, start + voiceRate / 4)])
            if let buffers = s.buffers, let sound = VoiceCapture.buffer(piece) { buffers(sound) }
            feed(s, piece)
        }
    }

    private func startCapture(_ s: Session, buffers: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        if s.fed {
            s.buffers = buffers
            s.capturing = true
            return
        }
        // The iPad's microphones come in very quiet in measurement mode, which keeps the system's gain off (12-06: voice
        // −43 dB over a −54 dB background, 33 of 74 s taken for silence); the default mode keeps it on. The iPhone stays as it was.
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        s.phoneStats.defaultMode = pad
        do {
            s.phoneStats.channels = try s.capture.start(samples: { [weak self] samples in
                Task { @MainActor in self?.feed(s, samples) }
            }, buffers: buffers, mode: pad ? .default : .measurement)
            s.capturing = true
        } catch {
            drop(s)
            show("没拿到麦克风，可以继续打字", error: true, hideAfter: .seconds(6))
        }
    }

    private func collectingCloudAudio(_ s: Session) -> Bool {
        s.route == .cloud && (s.cloudError == nil || s.cloudError == "provider" || s.cloudError == "bad_audio")
    }

    private func feed(_ s: Session, _ samples: [Int16]) {
        guard session === s, !s.stopping else { return }
        if s.request != nil {
            for event in s.pauseWatch.feed(samples) {
                switch event {
                case .quiet:
                    s.stretches.quiet()
                    s.phoneStats.pauses += 1
                case .speaking:
                    s.stretches.speaking()
                }
            }
        }
        s.all += samples
        if collectingCloudAudio(s) {
            let cuts = s.segmenter.feed(samples)
            for cut in cuts { encode(s, cut) }
        }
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
        if s.route == .cloud, s.sender == nil, s.cloudError == nil, s.lostAt == nil {
            waitForReady(s, until: voiceReleaseDeadline(pressed: s.pressed, released: .now))
        }
        mode = .finishing
        busy = true
        s.capture.stop()
        s.capturing = false
        if s.route == .cloud, s.cloudError == nil || s.cloudError == "provider" || s.cloudError == "bad_audio" {
            // The last stretch goes at once, so the server is already transcribing it while the iPhone says its
            // last words. Sending the whole recording instead (nothing went, yet the iPhone heard words) is
            // decided in settlePhone, once those words are in.
            if let tail = s.segmenter.finish() { encode(s, tail) }
            s.wake?.yield(())
        }
        if s.route == .cloud, s.cloudError == nil {
            if s.lostAt != nil {
                // ✓ while the connection is down: 60 s more for it to come back, then the recording waits for 重试.
                s.giveUpAt = ContinuousClock.now.advanced(by: .seconds(60))
                show("网络断了，网络回来就接着转写…")
                s.lostPill = pill?.serial
            } else {
                showCloudProgress(s)
            }
        }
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
                self.over(s)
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
                    let reply = try await s.model.voiceCall("voice", query: self.query(s), audio: s.transcriptionWAV(), type: "audio/wav")
                    text = reply["text"].string()
                    raw = reply["raw"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                    tidied = reply["tidied"].bool()
                }
                guard !s.dropped else { return }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.end()
                if text.isEmpty {
                    if source == "local" {
                        self.show("没听清", action: "换云端识别", hideAfter: .seconds(7)) { [weak self] in self?.cloudAgain(s) }
                    } else {
                        self.show("没听清", hideAfter: .seconds(4))
                    }
                    self.over(s)
                    return
                }
                self.place(s, text, raw: raw, tidied: tidied, cloud: source == "cloud")
                if source == "cloud" || !VoiceSettings.tidy { self.over(s) }
            } catch {
                guard !s.dropped else { return }
                self.end()
                self.show("没转成文字", action: s.all.isEmpty ? nil : "换云端识别", error: true, hideAfter: .seconds(10)) { [weak self] in self?.cloudAgain(s) }
                self.over(s)
            }
        }
    }

    /// ✕ or sliding up: the recording goes; the computer is told to drop it.
    #if DEBUG
    func showStoreVoice() async {
        let sample = DemoStore(english: LaunchOptions.english)
        mode = .hold
        seconds = 4
        levels = (0..<80).map { Float(1 + ($0 * 13 % 19)) / 24 }
        heard = sample.dictated
        for letter in sample.partial {
            guard !Task.isCancelled, mode == .hold else { return }
            partial.append(letter)
            try? await Task.sleep(for: .milliseconds(45))
        }
    }
    #endif

    func cancel() {
        #if DEBUG
        if LaunchOptions.storeVoice, session == nil {
            mode = .idle
            heard = ""
            partial = ""
            levels = []
            seconds = 0
            return
        }
        #endif
        guard let s = session else { return }
        drop(s)
        cancelOnComputer(s)
    }

    private func drop(_ s: Session) {
        s.stopping = true
        s.dropped = true
        if s.route == .cloud {
            let socket = s.socket
            s.socket = nil
            closeCloud(s)
            Task {
                try? await socket?.send(.string(#"{"type":"cancel"}"#))
                socket?.cancel(with: .normalClosure, reason: nil)
            }
        }
        if s.capturing { s.capture.stop() }
        s.capturing = false
        s.sender?.cancel()
        s.transcript?.cancel()
        s.phoneFeed.replace(with: nil)
        s.recognition?.cancel()
        if s.route != .computer { busy = false }
        end()
        session = nil
        over(s)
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

    // MARK: Pro transcription

    private func encode(_ s: Session, _ range: Range<Int>) {
        s.chunkSeconds.append(Double(range.count) / Double(voiceRate))
        let samples = Array(s.all[range])
        s.chunks.append(Task.detached {
            let adjusted = voiceGain(samples)
            let bytes = (try? VoiceCapture.m4a(adjusted.samples)) ?? wavBytes(adjusted.samples)
            return (bytes, adjusted.gainDB)
        })
        s.wake?.yield(())
    }

    private func showCloudProgress(_ s: Session) {
        show("Pro 转写中…")
        s.progressPill = pill?.serial
    }

    private func clearCloudProgress(_ s: Session) {
        if let serial = s.progressPill, pill?.serial == serial { pill = nil }
        s.progressPill = nil
    }

    private func closeCloud(_ s: Session) {
        clearCloudProgress(s)
        s.connectionID = UUID()
        s.deadline?.cancel()
        s.receiver?.cancel()
        s.pinger?.cancel()
        s.sender?.cancel()
        s.wake?.finish()
        s.socket?.cancel(with: .goingAway, reason: nil)
        s.socket = nil
        s.sender = nil
        s.pinger = nil
        s.wake = nil
    }

    private func waitForReady(_ s: Session, until deadline: ContinuousClock.Instant) {
        let id = s.connectionID
        s.deadline = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if s.connectionID == id && s.sender == nil { failCloud(s, "offline") }
        }
    }

    private func elapsedMS(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
    }

    private func connectCloud(_ s: Session, renew: Bool = false) {
        closeCloud(s)
        guard s.model.scope == s.chat.scope, s.model.device?.id == s.chat.device else { return }
        let id = s.connectionID
        s.cloudError = nil
        let started = ContinuousClock.now
        s.tries += 1
        if s.stopping {
            if s.lostAt == nil { showCloudProgress(s) }
            waitForReady(s, until: started.advanced(by: .seconds(3)))
        } else if s.lostAt != nil {
            // A reconnect that hangs counts as failed, so the next one is tried.
            waitForReady(s, until: started.advanced(by: .seconds(10)))
        }
        s.receiver = Task { [weak self] in
            guard let self else { return }
            do {
                let passStarted = ContinuousClock.now
                let pass = try await s.model.obtainVoicePass(force: renew)
                guard s.connectionID == id, s.model.cloudVoiceAvailable, s.chat.scope == s.model.scope,
                      s.chat.device == s.model.device?.id else { throw CancellationError() }
                s.passMS = self.elapsedMS(since: passStarted)
                var request = URLRequest(url: pass.url)
                request.setValue("Bearer " + pass.token, forHTTPHeaderField: "Authorization")
                let socket = URLSession.shared.webSocketTask(with: request)
                s.socket = socket
                socket.resume()
                let dictionary = s.model.voiceDictionary ?? VoiceDictionary(.null)
                let fields: [String: JSONValue] = ["type": "start", "format": "m4a", "app": .string(s.app),
                    "title": .string(s.title), "folder": .string(s.folder),
                    "existing": .string(String(s.draft.prefix(max(0, s.start)).suffix(400))), "tidy": .bool(s.wantsTidy)]
                let start = try dictionary.startFrame(fields: fields)
                try await socket.send(.string(String(decoding: start, as: UTF8.self)))
                while s.connectionID == id {
                    let frame = try await socket.receive()
                    guard s.connectionID == id else { return }
                    guard case let .string(line) = frame,
                          let message = CloudVoiceMessage(try JSONValue.parse(Data(line.utf8))) else { continue }
                    switch message {
                    case let .ready(_, _, resumes):
                        guard s.sender == nil else { continue }
                        s.connectMS = self.elapsedMS(since: started)
                        s.deadline?.cancel()
                        s.resumes = resumes
                        self.reconnected(s)
                        self.upload(s, socket: socket, id: id)
                        self.watchCloud(s, socket: socket, id: id)
                    case let .segment(seq, text):
                        s.parts[seq] = text
                        self.adoptPhoneLanguage(s, from: text)
                    case let .final(text, _, _, _):
                        guard s.stopping, s.finalWords == nil else { continue }
                        self.clearCloudProgress(s)
                        s.finalWords = text
                        s.chunks.removeAll()
                        s.chunkSeconds.removeAll()
                        s.all.removeAll()
                        self.applyCloud(s)
                        if !s.wantsTidy { self.closeCloud(s); return }
                    case let .tidy(text, _, _):
                        self.clearCloudProgress(s)
                        s.tidyWords = text
                        self.applyCloud(s)
                        self.closeCloud(s)
                        return
                    case .tidyFailed:
                        self.clearCloudProgress(s)
                        s.tidyFailed = true
                        self.applyCloud(s)
                        self.closeCloud(s)
                        return
                    case let .error(code, _):
                        self.failCloud(s, code)
                        return
                    }
                }
            } catch {
                guard s.connectionID == id else { return }
                let failure = error as? ServiceFailure
                s.quotaReset = failure?.voiceResets ?? ""
                let unauthorized = (s.socket?.response as? HTTPURLResponse)?.statusCode == 401
                self.failCloud(s, unauthorized ? "pass_expired" : failure?.detail ?? "offline")
            }
        }
    }

    private func upload(_ s: Session, socket: URLSessionWebSocketTask, id: UUID) {
        let (events, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        s.wake = wake
        wake.yield(())
        s.sender = Task {
            var seq = 0
            do {
                if s.resumes, let resume = cloudResume(parts: s.parts, seconds: s.chunkSeconds) {
                    try await socket.send(.string(String(decoding: try resume.frame.encoded(), as: UTF8.self)))
                    seq = resume.next
                }
                for await _ in events {
                    while seq < s.chunks.count {
                        let (bytes, gainDB) = await s.chunks[seq].value
                        guard s.connectionID == id else { return }
                        let header: JSONValue = ["type": "segment", "seq": .number(Double(seq))]
                        try await socket.send(.string(String(decoding: try header.encoded(), as: UTF8.self)))
                        try await socket.send(.data(bytes))
                        s.maxGainDB = max(s.maxGainDB, gainDB)
                        seq += 1
                    }
                    if s.settled {
                        s.phoneStats.english = s.recognizer?.locale.identifier.hasPrefix("en") == true
                        let stats = s.phoneStats.endStats(segmenter: s.segmenter, sent: seq, connectMS: s.connectMS,
                                                         passMS: s.passMS, tries: s.tries, gainDB: s.maxGainDB, reconnects: s.reconnects)
                        let end: JSONValue = ["type": "end", "stats": stats]
                        try await socket.send(.string(String(decoding: try end.encoded(), as: UTF8.self)))
                        guard s.connectionID == id else { return }
                        // The server answers pings only between messages it reads; after end it is busy with the last
                        // segments and the tidy, so the 60 s wait below takes over from the pings.
                        s.pinger?.cancel()
                        s.pinger = nil
                        s.deadline = Task {
                            do { try await Task.sleep(for: .seconds(60)) } catch { return }
                            if s.connectionID == id { self.failCloud(s, "offline") }
                        }
                        return
                    }
                }
            } catch {
                if s.connectionID == id { failCloud(s, "offline") }
            }
        }
    }

    private func failCloud(_ s: Session, _ code: String) {
        // A dropped, stalled or busy connection loses nothing: recording goes on, segments keep being cut, and a new
        // connection carries on from the segments already transcribed. After ✓ this goes on for 60 s; then 重试.
        if code == "offline" || code == "busy", s.finalWords == nil, !s.dropped, !s.cloudClosed,
           s.giveUpAt.map({ ContinuousClock.now < $0 }) ?? true {
            lostCloud(s)
            return
        }
        closeCloud(s)
        if s.finalWords != nil {
            s.tidyFailed = true
        } else if (code == "not_pro" || code == "pass_expired") && !s.renewed {
            s.renewed = true
            connectCloud(s, renew: true)
            return
        } else {
            s.cloudError = code
            if code == "too_long" && !s.stopping { finish(); return }
            if !s.settled { show(cloudNotice(s, code)) }
        }
        applyCloud(s)
    }

    /// The connection is down: everything recorded stays, segments keep being cut, and after a growing wait
    /// (cloudReconnectDelay) a new connection carries on from the segments already transcribed.
    private func lostCloud(_ s: Session) {
        closeCloud(s)
        let now = ContinuousClock.now
        if s.lostAt == nil { s.lostAt = now }
        if s.stopping && s.giveUpAt == nil { s.giveUpAt = now.advanced(by: .seconds(60)) }
        s.attempts += 1
        s.reconnects += 1
        if s.lostPill == nil || pill?.serial != s.lostPill {
            show(s.stopping ? "网络断了，网络回来就接着转写…" : "网络断了，正在重连，录音还在")
            s.lostPill = pill?.serial
        }
        let id = s.connectionID
        let delay = cloudReconnectDelay(attempt: s.attempts)
        s.receiver = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, s.connectionID == id, !s.dropped, !s.cloudClosed else { return }
            self.connectCloud(s)
        }
    }

    /// A connection is up again: the wait starts over, the notice goes, and after ✓ the progress shows again.
    private func reconnected(_ s: Session) {
        s.attempts = 0
        s.lostAt = nil
        s.giveUpAt = nil
        if let serial = s.lostPill, pill?.serial == serial { pill = nil }
        s.lostPill = nil
        if s.stopping && s.finalWords == nil { showCloudProgress(s) }
    }

    /// A stalled network (Wi‑Fi up, nothing getting through) raises no error by itself: a ping every 10 s that has no
    /// pong 10 s later counts as a dropped connection. The server pongs between the messages it reads, and it stops
    /// reading while three segments are being transcribed, which takes a few seconds; hence 10 s, not less.
    private func watchCloud(_ s: Session, socket: URLSessionWebSocketTask, id: UUID) {
        s.pinger?.cancel()
        s.pinger = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard s.connectionID == id else { return }
                let pong = PongBox()
                socket.sendPing { error in pong.answer(error == nil) }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard s.connectionID == id else { return }
                if pong.answered != true {
                    self?.failCloud(s, "offline")
                    return
                }
            }
        }
    }

    /// Pro could not be reached and the computer could not transcribe: the iPhone's words stay in the box, and 重试
    /// connects again, carrying on from the segments already transcribed, so nothing has to be said twice.
    private func offerCloudRetry(_ s: Session) {
        guard !s.dropped, !s.cloudClosed, s.target.key == s.chat, !s.chunks.isEmpty else { return }
        show("没连上 Pro 转写，录音还在", action: "重试", error: true) { [weak self] in
            guard let self, !s.dropped, !s.cloudClosed, s.target.key == s.chat else { return }
            s.cloudError = nil
            s.attempts = 0
            s.lostAt = nil
            s.giveUpAt = ContinuousClock.now.advanced(by: .seconds(60))
            self.showCloudProgress(s)
            self.connectCloud(s)
        }
    }

    private func cloudNotice(_ s: Session, _ code: String) -> String {
        switch code {
        case "quota":
            let date = s.quotaReset.isEmpty ? (s.model.account?.voice.resets ?? "") : s.quotaReset
            if !date.isEmpty {
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX")
                parser.dateFormat = "yyyy-MM-dd"
                let day = parser.date(from: date)?.formatted(.dateTime.month().day()) ?? date
                return LF("本月 Pro 语音时长用完了，%@ 重置", day)
            }
            return L("本月 Pro 语音时长用完了")
        case "too_long": return L("单次录音最长 5 分钟")
        case "provider", "bad_audio": return L("转写服务暂时出错")
        default: return L("这次没连上 Pro 转写")
        }
    }

    private func applyCloud(_ s: Session) {
        guard !s.dropped, !s.cloudClosed, s.settled, !s.waitingToApply else { return }
        guard s.target.key == s.chat else {
            s.cloudClosed = true
            closeCloud(s)
            over(s)
            return
        }
        if active {
            s.waitingToApply = true
            Task {
                while active && !s.dropped { try? await Task.sleep(for: .milliseconds(250)) }
                s.waitingToApply = false
                applyCloud(s)
            }
            return
        }
        if let code = s.cloudError {
            let notice = cloudNotice(s, code)
            switch code {
            case "provider", "bad_audio":
                show(notice, action: "重试", error: true) { [weak self] in
                    self?.connectCloud(s)
                }
                over(s)
            case "too_long":
                s.cloudClosed = true
                let words = s.parts.sorted { $0.key < $1.key }.map { $0.value }.joined()
                if !words.isEmpty { applyCloudWords(s, words) }
                if pill?.action == nil { show(notice, hideAfter: .seconds(5)) }
                s.all.removeAll()
                s.chunks.removeAll()
                s.chunkSeconds.removeAll()
                over(s)
            default:
                show(notice, hideAfter: .seconds(5))
                // Nothing is thrown away: the computer may transcribe the recording; when it cannot, the recording waits for
                // 重试, which carries on from the segments Pro already transcribed.
                Task {
                    // Only a successful fallback can still pass the words on to tidyIn.
                    var handedOn = false
                    defer { if !handedOn { over(s) } }
                    let fallback = await s.model.computerVoiceRoute()
                    guard !s.dropped, !s.cloudClosed, s.target.key == s.chat else { return }
                    if s.model.scope == s.chat.scope, s.model.device?.id == s.chat.device,
                       fallback != .phone, s.all.count >= voiceRate / 2 {
                        s.transcript = transcribe(s)
                        await s.transcript?.value
                        while active && !s.dropped { try? await Task.sleep(for: .milliseconds(250)) }
                        guard !s.dropped, !s.cloudClosed, s.target.key == s.chat else { return }
                        if s.transcriptAnswer?.reply != nil {
                            s.cloudClosed = true
                            handedOn = true
                            applyTranscript(s, placed: s.placed)
                            s.all.removeAll()
                            s.chunks.removeAll()
                            s.chunkSeconds.removeAll()
                            return
                        }
                        if s.transcriptAnswer?.off == true { s.model.forgetVoiceRoute(.phoneThenComputer) }
                    }
                    offerCloudRetry(s)
                }
            }
            return
        }
        guard let final = s.finalWords else { return }
        s.cloudClosed = !s.wantsTidy || s.tidyWords != nil || s.tidyFailed
        if !s.applied {
            s.applied = true
            if final.isEmpty && s.placed == nil { show("没听清", hideAfter: .seconds(4)) }
            if let placed = s.placed, proTranscriptMissesWords(phone: placed.text, pro: final) {
                s.keptPhoneWords = true
                // An empty transcript keeps the phone's words quietly, as before: 换成 Pro would only clear them.
                if final.contains(where: { $0.isLetter || $0.isNumber }) {
                    offerProTranscript(s, placed: placed, final: final)
                }
            } else {
                applyCloudWords(s, final)
            }
        }
        defer { if s.cloudClosed || s.keptPhoneWords { over(s) } }
        guard !s.keptPhoneWords else { return }
        if let tidy = s.tidyWords, !tidy.isEmpty, let placed = s.placed {
            guard let swapped = s.target.swapVoice(s.chat, placed, with: tidy) else {
                wordsChanged(s, text: tidy)
                return
            }
            finishTranscript(s, placed: swapped, raw: final, undo: nil)
        } else if s.tidyFailed, pill?.action == nil {
            show("整理没成功，保留原话", error: true, hideAfter: .seconds(4))
        }
    }

    private func offerProTranscript(_ s: Session, placed: VoicePlacement, final: String) {
        show("Pro 只转出一部分，保留了本机识别的字", action: "换成 Pro", hideAfter: .seconds(10)) { [weak self] in
            guard let self else { return }
            let text: String
            if let tidy = s.tidyWords, !tidy.isEmpty { text = tidy } else { text = final }
            guard let swapped = s.target.swapVoice(s.chat, placed, with: text) else {
                self.wordsChanged(s, text: text)
                return
            }
            s.placed = swapped
            self.show("已换成 Pro 转写", action: "撤销", hideAfter: .seconds(5)) { [weak self] in
                guard let restored = s.target.swapVoice(s.chat, swapped, with: placed.text) else {
                    self?.wordsChanged(s, text: placed.text)
                    return
                }
                s.placed = restored
            }
        }
    }

    private func applyCloudWords(_ s: Session, _ text: String) {
        guard !text.isEmpty else { return }
        cut = false
        let chat = s.target
        if let placed = s.placed {
            s.placed = chat.swapVoice(s.chat, placed, with: text)
        } else if chat.draft == s.draft {
            s.placed = chat.insertVoice(s.chat, text, start: s.start, end: s.end)
        }
        if s.placed == nil { wordsChanged(s, text: text) }
    }

    // MARK: The words in the draft

    @discardableResult
    private func place(_ s: Session, _ text: String, raw: String, tidied: Bool, cloud: Bool) -> VoicePlacement? {
        var inserted = false
        defer { if !inserted { over(s) } }
        let chat = s.target
        if chat.key != s.chat {
            show("对话已经换了", action: "填到这里", hideAfter: .seconds(12)) {
                if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
            }
            return nil
        }
        guard let placed = chat.insertVoice(s.chat, text, start: s.start, end: s.end) else { return nil }
        inserted = true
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
        var inserted = false
        defer { if !inserted { over(s) } }
        let chat = s.target
        let same = chat.draft == s.draft
        let start = same ? s.start : chat.draft.count
        let end = same ? s.end : start
        guard let placed = chat.insertVoice(s.chat, text, start: start, end: end) else { return }
        inserted = true
        finishTranscript(s, placed: placed, raw: raw, undo: nil)
    }

    /// The transcript replaces the phone's own words, when the box still holds them.
    private func replacePhoneWords(_ s: Session, _ placed: VoicePlacement, text: String, raw: String) {
        let chat = s.target
        guard let swapped = chat.swapVoice(s.chat, placed, with: text) else {
            wordsChanged(s, text: text)
            return
        }
        finishTranscript(s, placed: swapped, raw: raw, undo: placed.text)
    }

    /// 填到末尾: the words the phone put in were changed or are gone, so the transcript goes to the end instead.
    private func wordsChanged(_ s: Session, text: String) {
        show("输入框改过了，转写没换上", action: "填到末尾", hideAfter: .seconds(8)) {
            let chat = s.target
            if s.route == .cloud && chat.key != s.chat { return }
            if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
        }
        over(s)
    }

    /// The transcript is in the box: 整理 next when that is on, otherwise say it replaced the phone's words.
    private func finishTranscript(_ s: Session, placed: VoicePlacement, raw: String, undo: String?) {
        if s.route == .cloud && s.cloudError == nil {
            tidiedPill(s, VoicePlacement(at: placed.at, text: placed.text, raw: raw, draft: placed.draft))
            over(s)
        } else if VoiceSettings.tidy {
            tidyIn(s, VoicePlacement(at: placed.at, text: placed.text, raw: raw, draft: placed.draft))
        } else if let undo {
            show("已换成电脑转写", action: "撤销", hideAfter: .seconds(5)) {
                _ = s.target.swapVoice(s.chat, placed, with: undo)
            }
            over(s)
        } else {
            over(s)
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
                                                        audio: s.transcriptionWAV(), type: "audio/wav")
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
            over(s)
            return
        }
        show("电脑转写中…")
        let waiting = pill
        Task { [weak self] in
            await request.value
            while self?.active == true {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let self else { return }
            if self.pill == waiting { self.pill = nil }
            defer { if s.dropped || (s.route == .cloud && s.target.key != s.chat) { self.over(s) } }
            guard !s.dropped else { return }
            if s.route == .cloud && s.target.key != s.chat { return }
            self.applyTranscript(s, placed: placed)
        }
    }

    /// 重试: the same recording, sent again.
    private func retryTranscript(_ s: Session, placed: VoicePlacement?) {
        s.transcript = transcribe(s)
        waitForTranscript(s, placed: placed)
    }

    private func applyTranscript(_ s: Session, placed: VoicePlacement?) {
        var handedOn = false
        defer { if !handedOn { over(s) } }
        guard let answer = s.transcriptAnswer else {
            transcriptFailed(s, placed: placed)
            return
        }
        if answer.off {
            s.model.forgetVoiceRoute(s.route == .cloud ? .phoneThenComputer : s.route)
            if s.route != .cloud { route = VoiceRoute.phone }
            if placed == nil { show("没听清", hideAfter: .seconds(4)) }
            return
        }
        guard let reply = answer.reply else { return }
        let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            show(placed == nil ? "没听清" : "电脑没听清，保留 iPhone 的识别", hideAfter: .seconds(4))
            return
        }
        cut = false
        let said = reply["raw"].string().trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = said.isEmpty ? text : said
        let chat = s.target
        guard chat.key == s.chat else {
            show("对话已经换了", action: "填到这里", hideAfter: .seconds(12)) {
                if let key = chat.key { _ = chat.insertVoice(key, text, start: chat.draft.count) }
            }
            return
        }
        handedOn = true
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
        let text = placed == nil ? "没转成文字" : "电脑转写没成功，保留 iPhone 的识别"
        show(text, action: "重试", error: true, hideAfter: .seconds(8)) { [weak self] in
            self?.retryTranscript(s, placed: placed)
        }
        over(s)
    }

    private func tidyIn(_ s: Session, _ placed: VoicePlacement) {
        var started = false
        defer { if !started { over(s) } }
        guard !s.dropped, s.target.key == s.chat else { return }
        started = true
        show("整理中…")
        Task { [weak self] in
            defer { self?.over(s) }
            do {
                let draft = Array(s.target.draft)
                let upTo = min(placed.at, draft.count)
                let existing = String(draft[max(0, upTo - 400)..<upTo])
                let reply = try await s.model.deviceCall("voice/tidy", body: ["text": .string(placed.raw), "app": .string(s.app), "title": .string(s.title),
                                                                             "folder": .string(s.folder), "existing": .string(existing)])
                guard let self, !self.active else { return }
                let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != placed.text, let swapped = s.target.swapVoice(s.chat, placed, with: text) else {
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
            _ = s.target.swapVoice(s.chat, placed, with: placed.raw)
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
                let reply = try await s.model.voiceCall("voice", query: self?.query(s) ?? [], audio: s.transcriptionWAV(), type: "audio/wav")
                guard let self else { return }
                let text = reply["text"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    self.show("云端也没听清", hideAfter: .seconds(4))
                    return
                }
                let chat = s.target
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

    /// The recogniser in the language Pro last heard; Chinese when that one is not available.
    private func phoneRecognizer() -> SFSpeechRecognizer? {
        for language in [VoiceSettings.phoneLanguage, "zh-CN"] {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)), recognizer.isAvailable {
                return recognizer
            }
        }
        return nil
    }

    private func startPhone(_ s: Session, notice: Bool) {
        if SFSpeechRecognizer.authorizationStatus() == .authorized, let recognizer = phoneRecognizer() {
            s.recognizer = recognizer
            startRecognition(s, recognizer: recognizer)
            if notice {
                show(L(recognizer.supportsOnDeviceRecognition ? "这台电脑没开语音，用 iPhone 自带的识别" : "这台电脑没开语音，用 iPhone 自带的识别（可能联网）"))
            }
            let feed = s.phoneFeed
            startCapture(s) { buffer in feed.append(buffer) }
            return
        }
        // No words from the phone are coming; the recording is not lost where the computer can transcribe it.
        if s.route == .phone {
            drop(s)
            show("iPhone 的语音识别现在用不了，可以继续打字", error: true, hideAfter: .seconds(6))
            return
        }
        startCapture(s, buffers: nil)
    }

    private func startRecognition(_ s: Session, recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.contextualStrings = s.model.voiceDictionary?.contextualStrings(title: s.title, folder: s.folder) ?? []
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        s.phoneStats.tasks += 1
        let generation = s.phoneStats.tasks
        s.phoneStats.onDevice = request.requiresOnDeviceRecognition
        s.taskHeardWords = false
        s.request = request
        s.phoneFeed.replace(with: request)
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
            let errorCode = (error as NSError?)?.code ?? 0
            Task { @MainActor in
                self?.heardOnPhone(s, generation: generation, text: text, closes: closes,
                                   start: startsAt, end: endsAt, done: done, errorCode: errorCode)
            }
        }
    }

    /// The iPhone's own recogniser follows the language Pro hears: English speech gets English live words (the Chinese
    /// one heard 17 characters in 74 s on 12-06), and the next recording starts in that language.
    private func adoptPhoneLanguage(_ s: Session, from text: String) {
        // Compared by the first two letters: the recogniser may spell its locale zh-CN or zh_CN.
        guard let wanted = phoneRecognizerLanguage(for: text),
              !(s.recognizer?.locale.identifier ?? "").hasPrefix(String(wanted.prefix(2))) else { return }
        VoiceSettings.phoneLanguage = wanted
        guard recordingOnPhone(s), s.request != nil,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: wanted)), recognizer.isAvailable else { return }
        s.phoneFeed.replace(with: nil)
        s.recognition?.cancel()
        s.request = nil
        s.recognition = nil
        s.stretches.taskEnded()
        s.recognizer = recognizer
        startRecognition(s, recognizer: recognizer)
    }

    /// Each answer replaces only its own stretch; the stretches before a pause stay, shown as settled words.
    private func heardOnPhone(_ s: Session, generation: Int, text: String?, closes: Bool,
                              start: Double, end: Double, done: Bool, errorCode: Int) {
        guard session === s, generation == s.phoneStats.tasks, s.request != nil else { return }
        if errorCode != 0 { s.phoneStats.lastError = errorCode }
        if let text {
            if text.contains(where: { $0.isLetter || $0.isNumber }) { s.taskHeardWords = true }
            let trackWords = !s.stopping && collectingCloudAudio(s)
            let previous = trackWords ? s.stretches.text.filter { $0.isLetter || $0.isNumber }.count : 0
            s.stretches.take(text, closes: closes, start: start, end: end)
            if trackWords, s.stretches.text.filter({ $0.isLetter || $0.isNumber }).count > previous {
                s.segmenter.noteWords(at: s.all.count)
            }
            // Whoever hands the sound over reads the words here to the end.
            if mode != .finishing || s.fed {
                heard = s.stretches.settled
                partial = String(s.stretches.text.dropFirst(heard.count))
            }
        }
        guard done else { return }
        if mode == .finishing {
            settlePhone(s)
            return
        }
        guard recordingOnPhone(s) else { return }
        s.phoneFeed.replace(with: nil)
        s.request = nil
        s.recognition = nil
        s.stretches.taskEnded()
        s.phoneStats.ends += 1
        s.emptyInARow = s.taskHeardWords ? 0 : s.emptyInARow + 1
        guard let delay = recognitionRestartDelay(heardWords: s.taskHeardWords, emptyInARow: s.emptyInARow,
                                                  tasks: generation) else { return }
        if delay == .zero {
            if let recognizer = s.recognizer, recognizer.isAvailable { startRecognition(s, recognizer: recognizer) }
        } else {
            Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.recordingOnPhone(s), generation == s.phoneStats.tasks,
                      let recognizer = s.recognizer, recognizer.isAvailable else { return }
                self.startRecognition(s, recognizer: recognizer)
            }
        }
    }

    private func recordingOnPhone(_ s: Session) -> Bool {
        session === s && mode != .finishing && s.capturing && !s.stopping && !s.dropped
    }

    private func finishPhone(_ s: Session) {
        guard let request = s.request else {
            // No phone's words are coming (its recogniser was unavailable): settle at once for the computer's.
            settlePhone(s)
            return
        }
        s.phoneFeed.replace(with: nil)
        request.endAudio()
        // The recogniser says its last word shortly after the audio ends; it gets two seconds, and more when it had to catch up.
        let wait = s.fed ? 4 + min(56, s.behind / 2) : 2
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.session === s, self.mode == .finishing else { return }
            self.cut = true
            self.settlePhone(s)
        }
    }

    private func settlePhone(_ s: Session) {
        guard session === s else { return }
        session = nil
        busy = false
        let text = s.stretches.text
        s.phoneFeed.replace(with: nil)
        s.recognition?.cancel()
        end()
        if s.route == .cloud {
            // finish() already sent the last stretch. Nothing went at all, yet the iPhone heard words: the whole
            // recording (its last 120 s) goes, so a level judged too low never loses what was said.
            if s.cloudError == nil || s.cloudError == "provider" || s.cloudError == "bad_audio",
               s.chunks.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !s.all.isEmpty {
                let start = max(0, s.all.count - 120 * voiceRate)
                encode(s, start..<s.all.count)
            }
            s.placed = text.isEmpty ? nil : place(s, text, raw: text, tidied: false, cloud: false)
            s.phoneStats.parts = s.stretches.count
            s.phoneStats.characters = text.count
            s.settled = true
            s.wake?.yield(())
            applyCloud(s)
            return
        }
        if s.route == .phoneThenComputer {
            // The phone's words go in at once; the computer's transcript replaces them when it comes.
            let placed: VoicePlacement? = text.isEmpty ? nil : place(s, text, raw: text, tidied: false, cloud: false)
            waitForTranscript(s, placed: placed)
            return
        }
        defer { over(s) }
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
    /// As far in as the words of the text box whose place it takes.
    var edge: CGFloat = 10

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
        .padding(.horizontal, edge)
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
    @Environment(\.newLook) private var newLook
    let model: AppModel
    let voice: VoiceInput
    /// Where the cursor or selection is now, in characters.
    let cursor: () -> (Int, Int)
    var target: VoiceTextTarget? = nil
    var asked: Binding<Bool>? = nil
    @State private var touching = false
    /// This touch started the recording (a later tap on ✓ ends it instead).
    @State private var startedByTouch = false
    @State private var holding: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let enabled = (target.map { $0.key != nil } ?? model.conversation.ready) && voice.route != nil
        let _ = drawn("mic", target.map { $0.key } ?? model.conversation.key)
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
        #if DEBUG
        .task(id: model.conversation.key) {
            if LaunchOptions.storeVoice, model.fixture, model.conversation.key?.chat == "draft" {
                // Let the normal key-change handler clear the previous conversation's recording first.
                await Task.yield()
                guard !Task.isCancelled else { return }
                await voice.showStoreVoice()
            }
        }
        #endif
        .task(id: model.device?.id) { await voice.check(model) }
        .onChange(of: model.cloudVoiceAvailable) { Task { await voice.check(model) } }
        .onChange(of: scenePhase) {
            if scenePhase == .background && voice.active { voice.finish() }
            // Back in the app, the computer's voice may have been turned on or off meanwhile.
            if scenePhase == .active && voice.route != nil { voice.refresh(model) }
        }
        .onChange(of: target.map { $0.key } ?? model.conversation.key) { old, next in
            told("mic", old, next, "active \(voice.active)")
            // A page that has just been made may hear of this only when it is drawn again, for instance because somebody begins to
            // speak on it. Those words are for the right conversation (12-30).
            if model.grew(from: old, to: next) { voice.follow(next) } else if voice.speaksPast(next) { voice.cancel() }
        }
        .onDisappear { if voice.active { voice.cancel() } }
        // Asked for from the main page: as if tapped, once the computer or the phone can listen.
        .onChange(of: asked?.wrappedValue == true && enabled && voice.mode == .idle, initial: true) { _, go in
            guard go else { return }
            asked?.wrappedValue = false
            start(tap: true)
        }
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
        case .recording: return newLook ? Gilt.gold : Palette.ink
        case .press, .hold: return newLook ? Gilt.gold : Palette.danger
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
        guard let known = voice.route else { return }
        let route = model.recordingRoute(known: known)
        let phoneOnly = route == .phone
        let speech = route != .computer
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            if speech && SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                Task {
                    _ = await requestSpeech()
                    if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized {
                        permissionError("没有语音识别权限：到 设置 → 遥应 里打开语音识别；可以继续打字。")
                        return
                    }
                    begin(tap: true)
                }
                return
            }
            if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized {
                permissionError("没有语音识别权限：到 设置 → 遥应 里打开语音识别；可以继续打字。")
                return
            }
            begin(tap: tap)
        case .undetermined:
            Task {
                guard await AVAudioApplication.requestRecordPermission() else {
                    permissionError("没有麦克风权限：到 设置 → 遥应 里打开麦克风；可以继续打字。")
                    return
                }
                if speech && SFSpeechRecognizer.authorizationStatus() == .notDetermined { _ = await requestSpeech() }
                if phoneOnly && SFSpeechRecognizer.authorizationStatus() != .authorized {
                    permissionError("没有语音识别权限：到 设置 → 遥应 里打开语音识别；可以继续打字。")
                    return
                }
                begin(tap: true)
            }
        default:
            permissionError("没有麦克风权限：到 设置 → 遥应 里打开麦克风；可以继续打字。")
        }
    }

    private func permissionError(_ text: String) {
        if let target {
            if target.key != nil { voice.permissionError(text) }
        } else {
            model.workspace.error = text
        }
    }

    private func begin(tap: Bool) {
        let (start, end) = cursor()
        voice.begin(model, start: start, end: end, target: target)
        if tap { voice.toTap() }
    }

    private func requestSpeech() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { (done: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in done.resume(returning: status) }
        }
    }
}

struct VoicePillLine: View {
    let voice: VoiceInput
    let pill: VoicePill
    var edge: CGFloat = 10

    var body: some View {
        // Voice says what it is doing, with the one thing that can be done about it (web .voice-pill).
        HStack(spacing: 4) {
            Text(L(pill.text))
                .noteFont()
                .foregroundStyle(pill.error ? Palette.danger : Palette.muted)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            if let action = pill.action {
                Button(L(action)) { voice.runPill() }
                    .buttonStyle(PillStyle(kind: .text, minHeight: 32))
            }
        }
        .padding(.leading, edge)
        .padding(.trailing, 2)
        .padding(.top, 2)
        .task(id: pill.serial) {
            AccessibilityNotification.Announcement(L(pill.text)).post()
            guard pill.hideAfter > .zero else { return }
            try? await Task.sleep(for: pill.hideAfter)
            if !Task.isCancelled, voice.pill?.serial == pill.serial { voice.pill = nil }
        }
    }
}

/// The two sheet composers append dictation to their own editable first-message field.
struct DraftVoiceControls: View {
    let model: AppModel
    let voice: VoiceInput
    @Binding var text: String
    let title: String
    let folder: String
    let currentKey: () -> ChatKey?
    /// The main page asked for the microphone.
    var speak: Binding<Bool>? = nil
    /// Moves the row of buttons; the words above it stay.
    var lead: CGFloat = 0
    /// Stands right of the microphone, or in its place when nothing here can listen ([mic] false); away while it records.
    var beside: (_ mic: Bool) -> AnyView = { _ in AnyView(EmptyView()) }
    @State private var visit: UUID?

    var body: some View {
        let lifetime = $visit
        let opened = visit
        let key = currentKey
        let target = VoiceTextTarget(text: $text, title: title, folder: folder) {
            guard let opened, lifetime.wrappedValue == opened else { return nil }
            return key()
        }
        VStack(alignment: .leading, spacing: 0) {
            if let pill = voice.pill { VoicePillLine(voice: voice, pill: pill, edge: 0) }
            if voice.active { VoiceLive(voice: voice, edge: 0) }
            HStack(spacing: 0) {
                if voice.active { VoiceBar(voice: voice).padding(.trailing, 8) }
                MicButton(model: model, voice: voice, cursor: {
                    let end = target.draft.count
                    return (end, end)
                }, target: target, asked: speak)
                .frame(width: voice.route == nil ? 0 : nil)
                .opacity(voice.route == nil ? 0 : 1)
                if !voice.active { beside(voice.route != nil) }
            }
            .padding(.leading, lead)
        }
        .onAppear { visit = UUID() }
        .onDisappear {
            visit = nil
            voice.leaveDraft()
        }
    }
}
