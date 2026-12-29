import Foundation
import Testing
import TeleplyDemo
import TeleplyIsland
import TeleplyModel
@testable import TeleplyState

/// A phone whose microphone, recogniser and cards do what a test says.
private final class PretendPhone: KeyParts {
    final class Ear: KeyEar {
        var refuses = false
        var silent = false
        var taken = false
        var opened = 0
        var closed = 0
        private var on = false
        func open() throws {
            opened += 1
            if refuses { throw URLError(.cannotOpenFile) }
            on = true
        }
        func read() -> [Int16] { silent || !on ? [] : (0..<4_000).map { Int16(3_000 * sin(Double($0) * 0.13)) } }
        func close() {
            if on { closed += 1 }
            on = false
        }
    }

    final class Listener: KeyListener {
        let text: String
        let phoneOnly: Bool
        var ready: Bool
        let all: Bool
        var heard = 0
        var finished = false
        var dropped = false
        var trouble: String?
        init(_ text: String, phoneOnly: Bool, ready: Bool, all: Bool) {
            self.text = text
            self.phoneOnly = phoneOnly
            self.ready = ready
            self.all = all
        }
        var words: String { finished && heard > 0 ? text : "" }
        var whole: Bool { finished && all }
        var done: Bool { finished || trouble != nil }
        func hear(_ samples: [Int16]) { heard += samples.count }
        func finish() { finished = true }
        func drop() { dropped = true }
    }

    var inFront = true
    var microphone: Bool? = true
    var answer = true
    var recogniser = true
    var busy = false
    var cards = true
    var system = "26.5|70"
    var text = "what is new"
    var phoneText = "from the phone"
    var ready = true
    /// Whether the computer, and the phone, make out all that was said.
    var all = true
    var phoneAll = true
    var readsAloud = false
    var swipes: [String: @MainActor () -> Void] = [:]
    let mic = Ear()
    var listeners: [Listener] = []
    var log: [String] = []
    var shown: [String] = []
    var held = 0
    /// What stayed on the lock screen.
    var left: VoiceCardState?
    var expire: (@MainActor @Sendable () -> Void)?

    func askMicrophone() async -> Bool {
        microphone = answer
        return answer
    }
    func elsewhere() -> Bool { busy }
    func ear() -> any KeyEar { mic }
    func listener(_ model: AppModel, phoneOnly: Bool) -> any KeyListener {
        let next = Listener(phoneOnly ? phoneText : text, phoneOnly: phoneOnly, ready: phoneOnly || ready, all: phoneOnly ? phoneAll : all)
        listeners.append(next)
        return next
    }
    func show(_ session: String, _ state: VoiceCardState, swiped: @escaping @MainActor () -> Void) throws {
        log.append("show")
        shown.append(session)
        swipes[session] = swiped
    }
    func update(_ session: String, _ state: VoiceCardState, aloud: Bool) { log.append(state.phase.rawValue + (aloud ? "!" : "")) }
    func end(_ session: String, _ state: VoiceCardState?) {
        log.append(state == nil ? "end" : "stays")
        left = state
    }
    func feel() { log.append("feel") }
    func hold(_ expired: @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void {
        held += 1
        expire = expired
        return { self.held -= 1 }
    }
    func localized(_ sentence: String) -> String { sentence }
}

@MainActor
struct KeyVoiceTests {
    private let phone = PretendPhone()
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!

    private func ready(_ transport: (any RelayTransport)? = nil) async -> (KeyVoice, AppModel) {
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: transport ?? DemoTransport(), demo: { DemoTransport() }, pacer: IdlePacer(),
                                                   newScope: { "scope-1" }), groupingDefaults: defaults)
        await AppModelTests().signedInOnA(model)
        await model.workspace.read?.value
        let voice = KeyVoice(phone, defaults: defaults)
        voice.model = model
        voice.countdown = 0.4
        voice.arrival = 1
        model.unsentPlaced = { voice.placed($0) }
        return (voice, model)
    }

    /// The second press comes later than one press delivered twice would.
    private func speak(_ time: Duration = .milliseconds(700)) async { try? await Task.sleep(for: time) }

    private func until(_ time: Duration = .seconds(6), _ done: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + time
        while !done() {
            if ContinuousClock.now > end { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func sent(_ model: AppModel) -> [String] { model.jobs.jobs.map(\.text) }

    @Test func behindAnotherAppItGoesOutAtOnce() async throws {
        let (voice, model) = await ready()
        model.setForeground(false)
        phone.inFront = false
        let screen = model.screen, draft = model.workspace.saved
        #expect(await voice.press() == .done)
        let ask = try #require(voice.ask)
        #expect(ask.phase == .recording && phone.log == ["show", "feel", "recording"] && !ask.levels.isEmpty)
        // The same press once more: nothing.
        #expect(await voice.press() == .done && ask.phase == .recording)
        await speak()
        #expect(await voice.press() == .done)
        #expect(phone.mic.closed == 1 && phone.held == 1)
        #expect(await until { ask.phase == .sent })
        #expect(!phone.log.contains("counting") && sent(model) == ["what is new"])
        #expect(model.screen == screen && model.workspace.saved == draft && model.workspace.pane == nil)
        #expect(await until { voice.ask == nil && phone.held == 0 })
        #expect(phone.log.last == "end" && !phone.log.contains { $0.hasSuffix("!") })
        #expect(phone.listeners.count == 1 && phone.listeners[0].heard >= voiceRate / 2)
        #expect(voice.follow(ask.id) == ask.errand.request.map(KeyVoice.Trace.request))
    }

    @Test func inTheAppTheWordsCanBeTakenBack() async throws {
        let (voice, model) = await ready()
        voice.countdown = 3
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .counting })
        #expect(ask.words == "what is new" && ask.until != nil)
        let other = await voice.change("another"), changed = await voice.change(ask.id)
        #expect(!other && changed && voice.ask == nil && voice.follow(ask.id) == .draft(model.app))
        #expect(model.workspace.saved["first_message"].string() == "what is new")
        await speak(.milliseconds(300))
        #expect(sent(model).isEmpty && phone.held == 0)
        model.workspace.edit("first_message", "")

        // ✕ while it is still said.
        _ = await voice.press()
        let second = try #require(voice.ask)
        voice.cancel(second.id)
        #expect(voice.ask == nil && phone.mic.opened == 2 && phone.log.last == "end")
        await speak(.milliseconds(300))
        #expect(sent(model).isEmpty && model.workspace.saved["first_message"].string().isEmpty)
    }

    @Test func aThirdPressOrLeavingSendsAtOnce() async throws {
        let (voice, model) = await ready()
        voice.countdown = 30
        for leaving in [false, true] {
            phone.inFront = true
            _ = await voice.press()
            await speak()
            _ = await voice.press()
            let ask = try #require(voice.ask)
            #expect(await until { ask.phase == .counting })
            if leaving {
                phone.inFront = false
            } else {
                await speak()
                _ = await voice.press()
            }
            #expect(await until { ask.phase == .sent })
            // The next question does not wait for this one to go away.
            await speak()
        }
        #expect(sent(model).count == 2)
    }

    @Test func aSystemThatRefusesIsNotAskedForever() async {
        let (voice, model) = await ready()
        model.setForeground(false)
        // A call keeps the microphone from everybody, also from the app in front: that says nothing of the system.
        phone.mic.refuses = true
        for _ in 0..<3 {
            phone.inFront = false
            #expect(await voice.press() == .front && voice.ask == nil && phone.log.suffix(2) == ["show", "end"])
            phone.inFront = true
            #expect(await voice.goOn() == .done && voice.ask == nil && voice.hint != nil)
        }
        #expect(phone.mic.opened == 6)
        // Refused behind, and given at once in front: twice is enough.
        for _ in 0..<2 {
            phone.inFront = false
            phone.mic.refuses = true
            #expect(await voice.press() == .front && voice.ask == nil)
            phone.inFront = true
            phone.mic.refuses = false
            #expect(await voice.goOn() == .done && voice.ask?.phase == .recording && voice.hint == nil)
            voice.forget()
        }
        phone.inFront = false
        #expect(phone.mic.opened == 10)
        #expect(await voice.press() == .front && phone.mic.opened == 10)
        // Another version of the system is asked again.
        phone.system = "27.0|70"
        #expect(await voice.press() == .done && voice.ask?.phase == .recording)
        voice.forget()
        // Without cards nothing listens behind another app.
        phone.cards = false
        #expect(await voice.press() == .front)
    }

    @Test func theAppCannotComeForward() async {
        let (voice, model) = await ready()
        voice.stranded()
        #expect(phone.log == ["show", "failed!"] && voice.ask == nil && phone.shown.count == 1)
        let first = voice.follow(phone.shown[0]), again = voice.follow(phone.shown[0])
        #expect(first == .begin && again == nil && sent(model).isEmpty)
    }

    @Test func aMicrophoneWithoutSound() async {
        let (voice, model) = await ready()
        phone.mic.silent = true
        #expect(await voice.press() == .done)
        #expect(voice.ask == nil && voice.hint != nil && phone.log.last == "end")
        phone.inFront = false
        #expect(await voice.press() == .front && voice.ask == nil && sent(model).isEmpty)
    }

    @Test func aCallKeepsTheWords() async throws {
        let (voice, model) = await ready()
        model.setForeground(false)
        phone.inFront = false
        _ = await voice.press()
        await speak(.milliseconds(300))
        phone.mic.taken = true
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .kept })
        #expect(sent(model).isEmpty && model.workspace.saved["first_message"].string() == "what is new")
        #expect(ask.note == Labels.pick("录音断了，先放在新对话里", english: "The recording broke off. Kept in a new conversation."))
        #expect(phone.log.contains("kept!"))
        #expect(await until(.seconds(9)) { voice.ask == nil })
        #expect(phone.log.last == "stays" && phone.held == 0 && voice.follow(ask.id) == .draft(model.app))
    }

    @Test func thePhoneListensWhenNobodyElseUnderstands() async throws {
        let (voice, model) = await ready()
        phone.text = ""
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        #expect(await until { !sent(model).isEmpty })
        #expect(sent(model) == ["from the phone"] && phone.listeners.map(\.phoneOnly) == [false, true])
        #expect(phone.listeners[1].heard >= phone.listeners[0].heard)
        #expect(await until { voice.ask == nil })
        // Nobody comes from the computer at all: the phone has everything from the first moment.
        phone.ready = false
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        #expect(await until { sent(model).count == 2 })
        #expect(phone.listeners.map(\.phoneOnly) == [false, true, false, true] && phone.listeners[3].heard >= voiceRate / 2)
        #expect(await until { voice.ask == nil })
        phone.ready = true
        phone.recogniser = false
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .failed })
        #expect(sent(model).count == 2 && ask.note != nil)
    }

    @Test func halfAQuestionIsNotSent() async throws {
        let (voice, model) = await ready()
        phone.all = false
        phone.text = "what is"
        phone.phoneAll = false
        phone.phoneText = "what is ne"
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .kept })
        #expect(ask.note == Labels.pick("没听全，先放在新对话里", english: "Not all of it was caught. Kept in a new conversation."))
        #expect(sent(model).isEmpty && model.workspace.saved["first_message"].string() == "what is ne")
        model.workspace.edit("first_message", "")
        // The phone has all of it.
        phone.phoneAll = true
        phone.phoneText = "what is new"
        await speak()
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        #expect(await until { !sent(model).isEmpty })
        #expect(sent(model) == ["what is new"] && model.workspace.saved["first_message"].string().isEmpty)
    }

    @Test func nobodyMayMakeOutTheWords() async throws {
        let (voice, model) = await ready()
        phone.recogniser = false
        _ = await voice.press()
        let ask = try #require(voice.ask)
        phone.listeners.last?.trouble = "no access"
        #expect(await until(.seconds(1)) { ask.phase == .failed })
        #expect(ask.note == "no access" && phone.mic.closed == 1 && sent(model).isEmpty)
    }

    @Test func aCardTakenOffTheLockScreen() async throws {
        let (voice, model) = await ready()
        // The capsule is there: only the card goes.
        _ = await voice.press()
        let seen = try #require(voice.ask)
        phone.swipes[seen.id]?()
        #expect(seen.phase == .recording)
        voice.cancel(seen.id)
        model.setForeground(false)
        phone.inFront = false
        _ = await voice.press()
        await speak(.milliseconds(300))
        let ask = try #require(voice.ask)
        phone.swipes[ask.id]?()
        #expect(phone.mic.closed == 2)
        #expect(await until { ask.phase == .kept })
        #expect(sent(model).isEmpty && model.workspace.saved["first_message"].string() == "what is new")
    }

    @Test func whatGoesWrongLaterIsSaidToo() async throws {
        let transport = FirstMessageTransport()
        let (voice, model) = await ready(transport)
        // The computer has the words, and then makes no conversation of them.
        transport.answer("/api/chat/new") { _ in .json(#"{"state":"creating"}"#) }
        transport.answer("/api/chat/new/state") { turn in
            .json(turn == 1 ? #"{"state":"creating"}"# : #"{"state":"failed","message":"the disk is full"}"#)
        }
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let first = try #require(voice.ask)
        #expect(await until { first.phase == .sent })
        #expect(await until { voice.hint != nil })
        #expect(voice.hint?.text == "the disk is full" && voice.hint?.about == first.id)
        #expect(voice.follow(first.id) == first.errand.request.map(KeyVoice.Trace.request) && voice.hint == nil)
        #expect(await until { voice.ask == nil })

        // The computer cannot be reached, and somebody asks the next thing meanwhile.
        transport.answer("/api/chat/new/draft") { _ in
            try await Task.sleep(for: .milliseconds(1_200))
            return .json(#"{"error":"offline","code":"device_offline"}"#, status: 409)
        }
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let second = try #require(voice.ask)
        #expect(await until { second.phase == .sending })
        await speak()
        _ = await voice.press()
        let third = try #require(voice.ask)
        #expect(third !== second && third.phase == .recording)
        #expect(await until(.seconds(20)) { second.phase == .kept })
        #expect(voice.hint?.about == second.id && voice.hint?.text == second.note && voice.ask === third)
        #expect(model.workspace.saved["first_message"].string() == "what is new" && voice.follow(second.id) == .draft(model.app))
        voice.forget()
    }

    @Test func whoeverHearsTheScreenGetsMoreTime() async throws {
        let (voice, model) = await ready()
        phone.readsAloud = true
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .counting })
        #expect(ask.span >= 8 && (ask.until?.timeIntervalSinceNow ?? 0) > 6)
        voice.cancel(ask.id)
        #expect(sent(model).isEmpty)
    }

    @Test func theTimeRunsOut() async throws {
        let (voice, model) = await ready()
        model.setForeground(false)
        phone.inFront = false
        phone.ready = false
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(ask.phase == .reading)
        phone.listeners[0].hear([1])
        phone.listeners[0].finish()
        phone.expire?()
        #expect(ask.phase == .kept && phone.held == 0 && phone.log.last == "stays")
        #expect(ask.note == Labels.pick("没来得及发，先记在手机上", english: "No time to send it. Kept on this phone."))
        await speak(.milliseconds(200))
        #expect(model.workspace.saved["first_message"].string().isEmpty && defaults.object(forKey: "teleply.voice.unsent") != nil)
        // Back in the app they stand in a draft, and it says so.
        phone.inFront = true
        model.setForeground(true)
        #expect(await until { model.workspace.saved["first_message"].string() == "what is new" })
        #expect(await until { voice.hint != nil && defaults.object(forKey: "teleply.voice.unsent") == nil })
        #expect(voice.hint?.about.flatMap(voice.follow) == .draft(model.app) && sent(model).isEmpty)
    }

    @Test func whatIsNotOutIsKeptWhenTheTimeRunsOut() async throws {
        let transport = FirstMessageTransport()
        let (voice, model) = await ready(transport)
        // The computer's number for the message does not come.
        transport.answer("/api/chat/new/draft") { _ in
            try await Task.sleep(for: .seconds(30))
            return nil
        }
        model.setForeground(false)
        phone.inFront = false
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.phase == .sending })
        phone.expire?()
        #expect(ask.phase == .kept && phone.held == 0 && phone.left?.phase == .kept)
        phone.inFront = true
        model.setForeground(true)
        #expect(await until { !model.workspace.saved["first_message"].string().isEmpty })
        await speak(.milliseconds(300))
        // Once, and nothing goes out by itself later.
        #expect(model.workspace.saved["first_message"].string() == "what is new" && sent(model).isEmpty)
    }

    @Test func nobodySaysThatItArrived() async throws {
        let transport = FirstMessageTransport()
        let (voice, model) = await ready(transport)
        transport.answer("/api/chat/new") { _ in
            try await Task.sleep(for: .seconds(30))
            return nil
        }
        model.setForeground(false)
        phone.inFront = false
        _ = await voice.press()
        await speak()
        _ = await voice.press()
        let ask = try #require(voice.ask)
        #expect(await until { ask.errand.request != nil })
        phone.expire?()
        #expect(phone.held == 0 && phone.left?.phase == .failed && phone.left?.note == VoiceCardWords.lost(.sending))
        // It went out once, and is not in the draft too, or it would go twice.
        phone.inFront = true
        model.setForeground(true)
        #expect(await until { defaults.object(forKey: "teleply.voice.unsent") == nil })
        await speak(.milliseconds(300))
        #expect(sent(model).count == 1 && model.workspace.saved["first_message"].string().isEmpty)
    }

    @Test func whoMaySpeak() async {
        let (voice, model) = await ready()
        phone.busy = true
        #expect(await voice.press() == .done && phone.mic.opened == 0)
        phone.busy = false
        phone.microphone = nil
        phone.inFront = false
        #expect(await voice.press() == .front && phone.mic.opened == 0)
        phone.inFront = true
        phone.answer = false
        #expect(await voice.press() == .done && voice.hint != nil && phone.mic.opened == 0)
        phone.microphone = true
        model.expired = true
        #expect(await voice.press() == .done && voice.ask == nil && phone.mic.opened == 0)
        phone.inFront = false
        #expect(await voice.press() == .front)
    }
}
