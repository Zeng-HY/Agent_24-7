import Foundation
import Synchronization
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// The two sites' POST /account/login as a test sets them, each by its host (shared contract 12-07, item 7); every
/// other request goes to the demo service. Every request is kept.
final class SiteLoginTransport: RelayTransport, Sendable {
    enum Answer: Sendable {
        /// 400 账号或密码错误: with the code a relay from 12-07 adds, or without it, as the mainland relay answers today.
        case refused(code: Bool)
        /// The demo's own sign-in, with its cookie.
        case signedIn
        /// What URLSessionTransport throws once a request's deadline has passed.
        case timedOut
        case offline
        /// 429, as the relay answers when it limits sign-ins.
        case limited
    }

    let demo = DemoTransport()
    let log = RequestLog()
    let answers = Mutex<[String: Answer]>([:])

    func send(_ request: RelayRequest) async throws -> RelayResponse {
        await log.add(request)
        guard request.url.path == "/account/login" else { return try await demo.send(request) }
        switch answers.withLock({ $0[request.url.host ?? ""] }) ?? .signedIn {
        case .refused(let code):
            return .json(code ? #"{"error":"账号或密码错误","code":"bad_login"}"# : #"{"error":"账号或密码错误"}"#, status: 400)
        case .signedIn:
            return try await demo.send(request)
        case .timedOut:
            throw URLError(.timedOut)
        case .offline:
            throw URLError(.notConnectedToInternet)
        case .limited:
            return .json(#"{"error":"请在 42 秒后重试","code":"rate_limited","retry_after":42}"#, status: 429)
        }
    }

    /// The sign-ins asked, in order.
    func logins() async -> [RelayRequest] {
        await log.items.filter { $0.url.path == "/account/login" }
    }
}

/// 新装时默认的站, 服务所在地 and 登录's second try (shared contract 12-07, items 1 and 4–7).
@MainActor
struct SiteTests {
    let signIn = SessionCookie(value: "synthetic", expires: nil)

    /// The app as TeleplyApp builds it, with the phone's first preferred language a test sets (nil: no site is chosen,
    /// as in every other test).
    func app(store: LocalStore, vault: any CookieVault = MemoryCookieVault(), transport: any RelayTransport,
             language: String? = nil, defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!) -> AppModel {
        var languageSource: (@Sendable () -> String)?
        if let language { languageSource = { language } }
        return AppModel(services: AppServices(store: store, vault: vault, transport: transport, demo: { DemoTransport() },
                                              pacer: IdlePacer(), newScope: { "scope-new" }, newInstallLanguage: languageSource),
                        groupingDefaults: defaults)
    }

    /// A place as a phone that ran the app since 0.7.0 keeps it, on [origin] ("" for the compiled default).
    func savedPlace(_ store: LocalStore, origin: String) async {
        var place = Place()
        place.origin = origin
        place.movedToDomain = true
        await store.savePlace(place)
    }

    // MARK: The two sites

    @Test func theTwoSitesAndTheirAddresses() throws {
        #expect(ServiceOrigin.china == "https://app.pocketagentdesk.com")
        #expect(ServiceOrigin.global == "https://global.pocketagentdesk.com")
        #expect(ServiceOrigin.defaultAddress == ServiceOrigin.china)
        #expect(ServiceSite.cn.origin == ServiceOrigin.default)
        #expect(ServiceSite.global.origin.key == "https://global.pocketagentdesk.com/")
        #expect(ServiceSite.of(ServiceOrigin.default) == .cn)
        let shouted = try ServiceOrigin("https://GLOBAL.pocketagentdesk.com/")
        #expect(ServiceSite.of(shouted) == .global)
        #expect(ServiceSite.of(ServiceOrigin.formerDefault) == nil)
        let own = try ServiceOrigin("https://relay.example.invalid")
        #expect(ServiceSite.of(own) == nil)
        #expect(ServiceSite.cn.other == .global && ServiceSite.global.other == .cn)
        #expect(ServiceSite.allCases.map(\.rawValue) == ["cn", "global"])
    }

    @Test func aNewPhoneTakesItsSiteFromItsFirstLanguage() {
        for language in ["zh-Hans-CN", "zh-Hant-TW", "zh-HK", "zh"] {
            #expect(ServiceSite.forNewInstall(language: language) == .cn)
        }
        for language in ["en-US", "en-CN", "ja-JP", "fr", ""] {
            #expect(ServiceSite.forNewInstall(language: language) == .global)
        }
    }

    @Test func aPlaceMovedAsideStillCountsAsSaved() async throws {
        let at = temporaryFolder()
        let store = LocalStore(folder: at)
        #expect(await store.placeEverSaved() == false)
        try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
        #expect(await store.placeEverSaved() == false)
        try Data("not json".utf8).write(to: at.appendingPathComponent("place.json"))
        #expect(await store.placeEverSaved())
        _ = await store.place()
        #expect(!FileManager.default.fileExists(atPath: at.appendingPathComponent("place.json").path))
        #expect(await store.placeEverSaved())
    }

    @Test func whatCountsAsAWrongAccountOrPassword() {
        #expect(ServiceFailure(status: 400, body: Data(#"{"error":"账号或密码错误","code":"bad_login"}"#.utf8)).isBadLogin)
        #expect(ServiceFailure(status: 400, body: Data(#"{"error":"账号或密码错误"}"#.utf8)).isBadLogin)
        #expect(ServiceFailure(status: 401, code: "bad_login").isBadLogin)
        #expect(!ServiceFailure(status: 400, body: Data(#"{"error":"请输入有效的邮箱地址"}"#.utf8)).isBadLogin)
        #expect(!ServiceFailure(status: 429, body: Data(#"{"error":"账号或密码错误"}"#.utf8)).isBadLogin)
        #expect(!ServiceFailure(status: 500).isBadLogin)
    }

    // MARK: 新装时默认的站

    @Test func aNewPhoneInChineseStartsOnChinaMainland() async {
        let store = LocalStore(folder: temporaryFolder()), transport = WatchedTransport()
        let model = app(store: store, transport: transport, language: "zh-Hans-CN")
        model.start()
        await model.settle()
        #expect(model.origin == ServiceSite.cn.origin && model.screen == .login)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.china && saved.movedToDomain)
        let sent = await transport.log.items
        #expect(!sent.isEmpty && sent.allSatisfy { $0.url.host == "app.pocketagentdesk.com" })
    }

    @Test func aNewPhoneInAnotherLanguageStartsOnGlobal() async {
        let store = LocalStore(folder: temporaryFolder()), transport = WatchedTransport()
        let model = app(store: store, transport: transport, language: "en-US")
        model.start()
        await model.settle()
        #expect(model.origin == ServiceSite.global.origin && model.screen == .login)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.global && saved.movedToDomain)
        let sent = await transport.log.items
        #expect(!sent.isEmpty && sent.allSatisfy { $0.url.host == "global.pocketagentdesk.com" })
    }

    @Test func aPhoneThatRanTheAppBeforeStaysWhereItWas() async {
        let store = LocalStore(folder: temporaryFolder())
        await savedPlace(store, origin: "")
        let model = app(store: store, transport: WatchedTransport(), language: "en-US")
        model.start()
        await model.settle()
        #expect(model.origin == ServiceOrigin.default && model.screen == .login)
        let saved = await store.place()
        #expect(saved.origin.isEmpty)
    }

    @Test func aKeptSignInWithoutAPlaceIsAnEarlierInstall() async throws {
        for kept in [ServiceSite.cn.origin, ServiceSite.global.origin, ServiceOrigin.formerDefault] {
            let store = LocalStore(folder: temporaryFolder()), vault = MemoryCookieVault()
            try vault.write(kept.key, signIn)
            let model = app(store: store, vault: vault, transport: WatchedTransport(), language: "en-US")
            model.start()
            await model.settle()
            #expect(model.origin == ServiceOrigin.default)
            let saved = await store.place()
            #expect(saved.origin.isEmpty && saved.movedToDomain)
        }
    }

    @Test func aLockedKeychainLeavesTheChoiceForTheNextLaunch() async {
        let store = LocalStore(folder: temporaryFolder()), vault = LockableVault()
        let first = app(store: store, vault: vault, transport: WatchedTransport(), language: "en-US")
        first.start()
        await first.settle()
        #expect(first.origin == ServiceOrigin.default)
        #expect(await store.placeEverSaved() == false)
        vault.unlock()
        let again = app(store: store, vault: vault, transport: WatchedTransport(), language: "en-US")
        again.start()
        await again.settle()
        #expect(again.origin == ServiceSite.global.origin)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.global)
    }

    @Test func theChoiceIsMadeOnce() async {
        let store = LocalStore(folder: temporaryFolder())
        let first = app(store: store, transport: WatchedTransport(), language: "en-US")
        first.start()
        await first.settle()
        #expect(first.origin == ServiceSite.global.origin)
        let again = app(store: store, transport: WatchedTransport(), language: "zh-Hans-CN")
        again.start()
        await again.settle()
        #expect(again.origin == ServiceSite.global.origin)
    }

    @Test func withoutALanguageNothingIsChosen() async {
        let store = LocalStore(folder: temporaryFolder())
        let model = app(store: store, transport: WatchedTransport())
        model.start()
        await model.settle()
        #expect(model.origin == ServiceOrigin.default)
        let saved = await store.place()
        #expect(saved.origin.isEmpty && saved.movedToDomain)
    }

    // MARK: 服务所在地

    @Test func switchingSiteStartsOverWithNothingOfTheOldPlace() async {
        let store = LocalStore(folder: temporaryFolder()), transport = WatchedTransport()
        var place = Place()
        place.scope = "scope-1"
        place.device = DemoData.computerA
        place.chat = "demo"
        place.title = "原生阅读示例"
        place.app = "claude"
        place.movedToDomain = true
        await store.savePlace(place)
        let model = app(store: store, transport: transport)
        model.start()
        await model.settle()
        #expect(model.origin == ServiceOrigin.default)
        model.switchSite(to: ServiceOrigin.global)
        await model.settle()
        #expect(model.origin == ServiceSite.global.origin && model.screen == .login && model.error == nil)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.global && saved.scope.isEmpty && saved.device.isEmpty)
        #expect(saved.chat.isEmpty && saved.title.isEmpty && saved.app == "codex")
        let configs = await transport.log.items.filter { $0.url.path == "/account/config" }
        #expect(configs.last?.url.host == "global.pocketagentdesk.com")
        // Signed out: nothing to sign out of first.
        let paths = await transport.log.items.map(\.url.path)
        #expect(!paths.contains("/account/logout"))
        model.switchSite(to: ServiceOrigin.china)
        await model.settle()
        #expect(model.origin == ServiceSite.cn.origin)
        let back = await store.place()
        #expect(back.origin == ServiceOrigin.china)
        // The site in use: nothing is asked.
        let asked = await transport.log.items.count
        model.switchSite(to: ServiceOrigin.china)
        await model.settle()
        #expect(await transport.log.items.count == asked)
    }

    @Test func aSignedInSwitchSignsOutFirst() async throws {
        let store = LocalStore(folder: temporaryFolder()), vault = MemoryCookieVault(), transport = WatchedTransport()
        let model = app(store: store, vault: vault, transport: transport)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        #expect(model.account != nil && model.screen == .devices)
        #expect(try vault.read(ServiceSite.cn.origin.key) != nil)
        model.switchSite(to: ServiceOrigin.global)
        await model.settle()
        #expect(model.account == nil && model.screen == .login && model.error == nil)
        #expect(model.origin == ServiceSite.global.origin)
        #expect(try vault.read(ServiceSite.cn.origin.key) == nil)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.global)
        // 退出登录 on 中国大陆 came after 海外 answered, and everything after it went to 海外.
        let sent = await transport.log.items
        let out = try #require(sent.firstIndex { $0.url.path == "/account/logout" })
        #expect(sent[out].url.host == "app.pocketagentdesk.com")
        #expect(sent[..<out].contains { $0.url.path == "/account/config" && $0.url.host == "global.pocketagentdesk.com" })
        #expect(sent[(out + 1)...].allSatisfy { $0.url.host == "global.pocketagentdesk.com" })
    }

    @Test func aSiteThatDoesNotAnswerKeepsTheOneInUse() async {
        let relay = SignupConfigTransport()
        relay.byHost.withLock { $0["global.pocketagentdesk.com"] = SignupConfigTransport.Config(fails: true) }
        let store = LocalStore(folder: temporaryFolder())
        let model = app(store: store, transport: relay)
        model.start()
        await model.settle()
        model.switchSite(to: ServiceOrigin.global)
        await model.settle()
        #expect(model.origin == ServiceOrigin.default && model.screen == .login)
        #expect(model.error == "连不上海外站，请检查网络后重试。")
        let saved = await store.place()
        #expect(saved.origin.isEmpty)
    }

    @Test func eachSiteFillsInItsOwnRememberedEmail() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("mainland@example.invalid", forKey: "teleply.account." + ServiceSite.cn.origin.key)
        defaults.set("abroad@example.invalid", forKey: "teleply.account." + ServiceSite.global.origin.key)
        let model = app(store: LocalStore(folder: temporaryFolder()), transport: WatchedTransport(), defaults: defaults)
        model.start()
        await model.settle()
        #expect(model.rememberedAccount == "mainland@example.invalid")
        model.switchSite(to: ServiceOrigin.global)
        await model.settle()
        #expect(model.rememberedAccount == "abroad@example.invalid")
        model.switchSite(to: ServiceOrigin.china)
        await model.settle()
        #expect(model.rememberedAccount == "mainland@example.invalid")
    }

    @Test func registrationAndResetGoToTheSiteInUse() async {
        let store = LocalStore(folder: temporaryFolder()), transport = WatchedTransport()
        let model = app(store: store, transport: transport)
        model.start()
        await model.settle()
        model.switchSite(to: ServiceOrigin.global)
        await model.settle()
        model.register(email: "new@example.invalid", password: "twelve-chars")
        await model.settle()
        model.forgot(email: "new@example.invalid")
        await model.settle()
        let sent = await transport.log.items.filter { ["/account/register", "/account/forgot"].contains($0.url.path) }
        #expect(sent.map(\.url.path) == ["/account/register", "/account/forgot"])
        #expect(sent.allSatisfy { $0.url.host == "global.pocketagentdesk.com" && $0.headers["Origin"] == "https://global.pocketagentdesk.com" })
    }

    // MARK: 登录's second try

    @Test func anAccountOnGlobalIsFoundFromChinaMainland() async throws {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["app.pocketagentdesk.com": .refused(code: false), "global.pocketagentdesk.com": .signedIn] }
        let store = LocalStore(folder: temporaryFolder()), vault = MemoryCookieVault()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = app(store: store, vault: vault, transport: relay, defaults: defaults)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        #expect(model.origin == ServiceSite.global.origin && model.screen == .devices && model.account != nil)
        #expect(model.forms.said == "你的账号在海外站，已经切换过去" && model.error == nil)
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.global)
        #expect(try vault.read(ServiceSite.global.origin.key)?.value == "demo")
        #expect(defaults.string(forKey: "teleply.account." + ServiceSite.global.origin.key) == "user@example.invalid")
        let logins = await relay.logins()
        #expect(logins.map { $0.url.host ?? "" } == ["app.pocketagentdesk.com", "global.pocketagentdesk.com"])
        #expect(logins.map(\.deadline) == [RelayClient.defaultDeadline, 8])
    }

    @Test func anAccountOnChinaMainlandIsFoundFromGlobal() async {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["global.pocketagentdesk.com": .refused(code: true), "app.pocketagentdesk.com": .signedIn] }
        let store = LocalStore(folder: temporaryFolder())
        await savedPlace(store, origin: ServiceOrigin.global)
        let model = app(store: store, transport: relay)
        model.start()
        await model.settle()
        #expect(model.origin == ServiceSite.global.origin)
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        #expect(model.origin == ServiceSite.cn.origin && model.screen == .devices)
        #expect(model.forms.said == "你的账号在中国大陆站，已经切换过去")
        let saved = await store.place()
        #expect(saved.origin == ServiceOrigin.china)
    }

    @Test func aBadLoginOnBothSitesSaysOnlyTheFirst() async {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["app.pocketagentdesk.com": .refused(code: true), "global.pocketagentdesk.com": .refused(code: false)] }
        let store = LocalStore(folder: temporaryFolder())
        let model = app(store: store, transport: relay)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        #expect(model.origin == ServiceOrigin.default && model.screen == .login && model.account == nil)
        #expect(model.error == "账号或密码错误" && model.forms.said == nil)
        let saved = await store.place()
        #expect(saved.origin.isEmpty)
        let logins = await relay.logins()
        #expect(logins.map { $0.url.host ?? "" } == ["app.pocketagentdesk.com", "global.pocketagentdesk.com"])
    }

    @Test func anOtherSiteThatFailsLeavesOnlyTheFirstSitesError() async throws {
        for answer in [SiteLoginTransport.Answer.timedOut, .offline, .limited] {
            let relay = SiteLoginTransport()
            relay.answers.withLock { $0 = ["app.pocketagentdesk.com": .refused(code: true), "global.pocketagentdesk.com": answer] }
            let vault = MemoryCookieVault()
            let model = app(store: LocalStore(folder: temporaryFolder()), vault: vault, transport: relay)
            model.start()
            await model.settle()
            model.login(name: "user@example.invalid", password: "twelve-chars")
            await model.settle()
            #expect(model.origin == ServiceOrigin.default && model.screen == .login)
            #expect(model.error == "账号或密码错误")
            #expect(try vault.read(ServiceSite.global.origin.key) == nil)
            let logins = await relay.logins()
            #expect(logins.count == 2 && logins.last?.deadline == 8)
        }
    }

    @Test func anAddressSetByHandTriesOnlyItself() async {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["relay.example.invalid": .refused(code: true)] }
        let store = LocalStore(folder: temporaryFolder())
        await savedPlace(store, origin: "https://relay.example.invalid")
        let model = app(store: store, transport: relay)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        #expect(model.origin.header == "https://relay.example.invalid" && model.error == "账号或密码错误")
        let logins = await relay.logins()
        #expect(logins.map { $0.url.host ?? "" } == ["relay.example.invalid"])
    }

    @Test func oneTryOnTheOtherSitePerTap() async {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["app.pocketagentdesk.com": .refused(code: false), "global.pocketagentdesk.com": .refused(code: true)] }
        let model = app(store: LocalStore(folder: temporaryFolder()), transport: relay)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        let logins = await relay.logins()
        #expect(logins.map { $0.url.host ?? "" } == ["app.pocketagentdesk.com", "global.pocketagentdesk.com",
                                                     "app.pocketagentdesk.com", "global.pocketagentdesk.com"])
        #expect(model.origin == ServiceOrigin.default && model.error == "账号或密码错误")
    }

    @Test func onlyAWrongAccountOrPasswordLooksElsewhere() async {
        let relay = SiteLoginTransport()
        relay.answers.withLock { $0 = ["app.pocketagentdesk.com": .limited] }
        let model = app(store: LocalStore(folder: temporaryFolder()), transport: relay)
        model.start()
        await model.settle()
        model.login(name: "user@example.invalid", password: "twelve-chars")
        await model.settle()
        let logins = await relay.logins()
        #expect(logins.count == 1 && model.error == "请在 42 秒后重试")
    }
}
