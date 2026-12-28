import Foundation
import Synchronization
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// Lets a test hold one read of /account/config until it says go on, so two asks can be told apart.
actor SignupGate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting.removeAll()
    }
}

/// The relay's GET /account/config with the answer a test chose, and 登录 that can be turned down as the relay does
/// (400 账号或密码错误, relay_cloud.py); every other route is the demo service. Every request is kept.
final class SignupConfigTransport: RelayTransport, Sendable {
    struct Config: Sendable {
        var email: Bool
        var fails: Bool

        init(email: Bool = false, fails: Bool = false) {
            self.email = email
            self.fails = fails
        }
    }

    let demo = DemoTransport()
    let log = RequestLog()
    /// The answer for an address not named in [byHost].
    let config = Mutex(Config())
    /// The answers one address (by its host) gives, as a second service's would.
    let byHost = Mutex<[String: Config]>([:])
    /// While this is a request's host, its /account/config read waits for [gate].
    let heldHost = Mutex<String?>(nil)
    let gate = SignupGate()
    /// 登录 answers 400 账号或密码错误 while this is set.
    let loginRefused = Mutex(false)

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        await log.add(request)
        let path = request.url.path
        if path == "/account/config" {
            let host = request.url.host ?? ""
            if heldHost.withLock({ $0 }) == host { await gate.wait() }
            let answer = byHost.withLock { $0[host] } ?? config.withLock { $0 }
            if answer.fails { throw URLError(.notConnectedToInternet) }
            return .json(answer.email ? #"{"version":"fixture","email_enabled":true}"#
                                      : #"{"version":"fixture","email_enabled":false}"#)
        }
        if path == "/account/login", loginRefused.withLock({ $0 }) {
            return .json(#"{"error":"账号或密码错误"}"#, status: 400)
        }
        return try await demo.send(request)
    }
}

/// 11-29 (design §2, §3): 注册开没开 is three answers, a failed read is not "no", and 登录 asks again when it has no
/// answer yet or one ten minutes old, after a 登录 that failed, and on 重新检查是否开放注册 — one read at a time.
@MainActor
struct SignupFlagTests {
    let clock = TestClock()

    func app(_ relay: SignupConfigTransport) -> AppModel {
        let clock = clock
        return AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                              transport: relay, demo: { DemoTransport() }, pacer: IdlePacer(),
                                              newScope: { "scope-1" }, now: { clock.now }))
    }

    func configReads(_ relay: SignupConfigTransport) async -> [RelayRequest] {
        await relay.log.items.filter { $0.url.path == "/account/config" }
    }

    /// Waits until at least [count] /account/config asks have reached the relay.
    func waitForConfigReads(_ relay: SignupConfigTransport, _ count: Int) async {
        for _ in 0..<500 {
            if await configReads(relay).count >= count { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// What 登录's links line says for each of the three answers, and while a read is under way.
    @Test func whatLoginShowsUnderItsButton() async {
        #expect(signupNotice(.enabled, reading: false) == .forms)
        #expect(signupNotice(.enabled, reading: true) == .forms)
        #expect(signupNotice(.disabled, reading: false) == .closed)
        #expect(signupNotice(.disabled, reading: true) == .closed)
        #expect(signupNotice(.unknown, reading: true) == .checking)
        #expect(signupNotice(.unknown, reading: false) == .recheck)
        #expect(SignupNotice.forms.text == nil)
        #expect(SignupNotice.closed.text == "暂未开放注册")
        #expect(SignupNotice.checking.text == "正在确认是否开放注册…")
        #expect(SignupNotice.recheck.text == "重新检查是否开放注册")
        // A failed first read must not show the relay's "no".
        #expect(signupNotice(.unknown, reading: false).text != "暂未开放注册")
    }

    /// The bug (design §1): the launch read fails, and 登录 offers 重新检查是否开放注册 instead of 暂未开放注册.
    @Test func aFailedFirstReadOffersRecheckInsteadOfClosed() async {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.fails = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.screen == .login)
        #expect(model.error == "连不上服务器，请检查网络后重试。")
        #expect(model.signupFlag == .unknown)
        #expect(!model.signupReading)
        let notice = signupNotice(model.signupFlag, reading: model.signupReading)
        #expect(notice == .recheck)
        #expect(notice.text == "重新检查是否开放注册")
    }

    /// 登录 comes up again with no answer yet: it asks again, and a true this time brings 创建账号 and 忘记密码？ back.
    @Test func theLoginPageAsksAgainAndShowsTheLinks() async {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.fails = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .unknown)

        relay.config.withLock { $0.fails = false; $0.email = true }
        model.signupPageShown()
        await model.settle()
        #expect(model.signupFlag == .enabled)
        #expect(signupNotice(model.signupFlag, reading: model.signupReading) == .forms)
        #expect(await configReads(relay).count == 2)
    }

    /// The relay's explicit false is 暂未开放注册; coming back to the front with a fresh answer asks nothing, and ten
    /// minutes later it asks again.
    @Test func theRelaysNoClosesRegistrationAndTenMinutesAskAgain() async {
        let relay = SignupConfigTransport()
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .disabled)
        #expect(signupNotice(model.signupFlag, reading: model.signupReading).text == "暂未开放注册")

        let reads = await configReads(relay).count
        model.setForeground(false)
        model.setForeground(true)
        await model.settle()
        #expect(await configReads(relay).count == reads)
        #expect(model.signupFlag == .disabled)

        clock.advance(10 * 60 * 1000 + 1)
        relay.config.withLock { $0.email = true }
        model.setForeground(false)
        model.setForeground(true)
        await model.settle()
        #expect(await configReads(relay).count == reads + 1)
        #expect(model.signupFlag == .enabled)
    }

    /// A 登录 the relay turns down is a moment to ask again, while 注册 is still unknown (design §2.2).
    @Test func aFailedSignInAsksAgainWhileNothingIsKnown() async {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.fails = true }
        relay.loginRefused.withLock { $0 = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .unknown)

        relay.config.withLock { $0.fails = false; $0.email = true }
        model.login(name: "账号", password: "密码")
        await model.settle()
        #expect(model.screen == .login)
        #expect(model.error == "账号或密码错误")
        #expect(model.signupFlag == .enabled)
        #expect(await configReads(relay).count == 2)
    }

    /// A quiet read that fails keeps what was known and says nothing on 登录.
    @Test func aFailedReadKeepsTheKnownAnswerAndSaysNothing() async {
        let relay = SignupConfigTransport()
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .disabled && model.error == nil)

        clock.advance(10 * 60 * 1000 + 1)
        relay.config.withLock { $0.fails = true }
        model.signupPageShown()
        await model.settle()
        #expect(model.signupFlag == .disabled)
        #expect(model.error == nil)
        #expect(!model.busy && !model.signupReading)
    }

    /// A quiet read that succeeds takes away the launch's 连不上服务器 line (it is no longer true) and brings the two
    /// links back; 登录's own wrong-password line is left alone.
    @Test func aQuietReadThatSucceedsClearsTheOfflineLineAndKeepsLoginsWords() async {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.fails = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.error == "连不上服务器，请检查网络后重试。")
        #expect(signupNotice(model.signupFlag, reading: model.signupReading) == .recheck)

        // The service is back: the quiet read succeeds, so the launch's line goes and 创建账号/忘记密码？ come back.
        relay.config.withLock { $0.fails = false; $0.email = true }
        model.signupPageShown()
        await model.settle()
        #expect(model.signupFlag == .enabled)
        #expect(model.error == nil)
        #expect(signupNotice(model.signupFlag, reading: model.signupReading) == .forms)

        // 登录 turned down later keeps its own words, even as a quiet read succeeds again.
        relay.loginRefused.withLock { $0 = true }
        model.login(name: "账号", password: "密码")
        await model.settle()
        #expect(model.error == "账号或密码错误")
        clock.advance(10 * 60 * 1000 + 1)
        model.signupPageShown()
        await model.settle()
        #expect(model.error == "账号或密码错误")
        #expect(model.signupFlag == .enabled)
    }

    /// Another service address drops the old answer, and a read left over from it cannot land on the new one (design §2.4).
    @Test func anotherAddressDropsTheOldAnswerAndItsLateOne() async throws {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.email = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .enabled)

        // A read for the address in use, held while the address changes underneath it.
        let oldHost = try #require(URL(string: ServiceOrigin.defaultAddress)?.host)
        relay.heldHost.withLock { $0 = oldHost }
        model.recheckSignup()
        await waitForConfigReads(relay, 2)

        let newAddress = "https://relay-two.example.invalid"
        let newHost = try #require(URL(string: newAddress)?.host)
        relay.byHost.withLock { $0[newHost] = SignupConfigTransport.Config(email: false) }
        model.connect(newAddress)
        await model.settle()
        #expect(model.origin.header == newAddress)
        #expect(model.signupFlag == .disabled)

        // The old address answers at last: it is dropped, not taken for the address now in use.
        relay.heldHost.withLock { $0 = nil }
        await relay.gate.release()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.signupFlag == .disabled)
    }

    /// Only one /account/config read is under way at a time, however often 登录 asks (design §2.2).
    @Test func onlyOneReadIsUnderWayAtATime() async throws {
        let relay = SignupConfigTransport()
        relay.config.withLock { $0.fails = true }
        let model = app(relay)
        model.start()
        await model.settle()
        #expect(model.signupFlag == .unknown)

        let host = try #require(URL(string: ServiceOrigin.defaultAddress)?.host)
        relay.heldHost.withLock { $0 = host }
        relay.config.withLock { $0.fails = false; $0.email = true }
        model.signupPageShown()
        // The first read is held; asking twice more must not start another.
        model.signupPageShown()
        model.recheckSignup()
        #expect(model.signupReading)
        await waitForConfigReads(relay, 2)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await configReads(relay).count == 2)

        relay.heldHost.withLock { $0 = nil }
        await relay.gate.release()
        await model.settle()
        #expect(model.signupFlag == .enabled)
        #expect(await configReads(relay).count == 2)
    }

    /// The local demo draws its own 登录 and never asks the relay (design §2.5).
    @Test func theLocalDemoNeverAsks() async {
        let relay = SignupConfigTransport()
        let model = app(relay)
        model.openDemo()
        model.signupPageShown()
        await model.settle()
        #expect(model.fixture)
        #expect(await configReads(relay).isEmpty)
    }
}
