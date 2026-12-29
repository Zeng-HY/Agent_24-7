import Foundation
import TeleplyIsland
import TeleplyModel

/// 遥应通知 (relay_push.py; plan "Teleply - iOS 原生推送方案"): the service keeps this phone's push token for the
/// signed-in account and has Apple deliver "Claude · 我的电脑：有个对话好了" when a computer of the account says so; a tap
/// opens that conversation. The words are the service's, never the conversation's. The token follows the account,
/// not the sign-in: one that runs out after 7 days keeps them coming, and 退出登录 ends them.
extension AppModel {
    /// 设置 → 手机通知 shown, or the app back from the system's settings: the switch there, and whether the service
    /// has this phone for the account.
    public func pushRefresh() async {
        let permission = await services.push.permission()
        guard permission != .denied else {
            push.phase = .denied
            return
        }
        guard account != nil else {
            push.phase = .off
            return
        }
        do {
            let state = try await client.pushState(token: push.token)
            if services.push.wanted() && !state.registered && push.syncError == nil {
                push.syncError = "服务器未登记这台设备。"
            }
            if state.registered { push.syncError = nil }
            push.phase = !state.available ? .unavailable
                : state.registered && services.push.wanted() && permission == .allowed ? .on : .off
        } catch {
            if push.phase == .checking { push.phase = .off }
            push.note = describe(error)
        }
    }

    /// The 遥应通知 switch turned on: the system's question (it shows once), and this phone's push token kept by the
    /// service for the account. The switch shows how it went; [push.note] says only what went wrong (user 10-28: a
    /// plain switch, no words).
    public func pushTurnOn() async {
        guard !push.working else { return }
        push.working = true
        push.lastAttempt = clock()
        defer { push.working = false }
        push.note = nil
        var permission = await services.push.permission()
        if permission == .notAsked { permission = await services.push.ask() ? .allowed : .denied }
        guard permission == .allowed else {
            push.phase = .denied
            push.note = "系统里关了遥应的通知：到系统设置里打开以后再回来。"
            return
        }
        services.push.setWanted(true)
        guard let token = await pushTokenNow() else { push.syncError = push.note; return }
        do {
            try await client.pushRegister(token: token, environment: services.push.environment, label: services.push.label,
                                          version: services.push.version, language: IslandWords.language)
            push.syncError = nil
            push.phase = .on
        } catch {
            pushFailed(error)
        }
    }

    /// The switch turned off: the service forgets this phone for the account. The system's switch stays as it is; when
    /// the service cannot be told, it stays on, to be turned off again.
    public func pushTurnOff() async {
        guard !push.working else { return }
        push.working = true
        defer { push.working = false }
        push.note = nil
        do {
            if let token = push.token { try await client.pushUnregister(token: token) }
            push.syncError = nil
            services.push.setWanted(false)
            push.phase = .off
        } catch {
            push.note = describe(error)
        }
    }

    /// iOS gave this launch's push token (asked for at launch while 遥应通知 is wanted, and when it is turned on).
    public func pushToken(_ hex: String) {
        push.token = hex
        pushSync()
    }

    /// iOS gave no token: said where 打开 waits for one.
    public func pushTokenFailed(_ text: String) {
        push.tokenFailure = text.isEmpty ? "iOS 没有给出推送令牌" : text
        if pushWanted { push.syncError = push.tokenFailure; push.lastAttempt = clock() }
    }

    /// Signed in (at launch or 登录) with 遥应通知 wanted: the account gets this phone again. The service keeps one row
    /// per token, so this is quiet and harmless; one that fails is tried at the next launch.
    public func pushSync() {
        guard services.push.wanted(), let token = push.token, account != nil, !expired, !fixture else { return }
        guard !push.working else { return }
        push.working = true
        push.lastAttempt = clock()
        let client = client, platform = services.push, generation = clientGeneration
        Task {
            defer { push.working = false }
            do {
                try await client.pushRegister(token: token, environment: platform.environment, label: platform.label,
                                              version: platform.version, language: IslandWords.language)
                guard generation == clientGeneration, platform.wanted() else { return }
                push.syncError = nil
                push.note = nil
                if push.phase != .denied { push.phase = .on }
            } catch {
                guard generation == clientGeneration, platform.wanted() else { return }
                pushFailed(error)
            }
        }
    }

    public var pushWanted: Bool { services.push.wanted() }

    public func retryPushOnForeground() {
        guard pushWanted, push.syncError != nil, !push.working, account != nil, !fixture,
              clock().timeIntervalSince(push.lastAttempt ?? .distantPast) > 60 else { return }
        push.lastAttempt = clock()
        Task { await pushTurnOn() }
    }

    public func testNotification() async {
        guard !push.working, let token = push.token else { return }
        push.working = true
        defer { push.working = false }
        do { push.note = try await client.pushTest(token: token) }
        catch { push.note = describe(error) }
    }

    /// The token, asked of iOS when this launch has none yet; nil after 15 s or when iOS says why not.
    func pushTokenNow() async -> String? {
        if let token = push.token { return token }
        push.tokenFailure = nil
        services.push.register()
        for _ in 0..<75 {
            if let token = push.token { return token }
            if let failure = push.tokenFailure {
                push.note = "没拿到这部 iPhone 的推送令牌：" + failure
                return nil
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if push.token == nil { push.note = "没拿到这部 iPhone 的推送令牌，请稍后再试。" }
        return push.token
    }

    func pushFailed(_ error: any Error) {
        if let failure = error as? ServiceFailure, failure.code == "push_unavailable" { push.phase = .unavailable }
        push.syncError = describe(error)
        push.note = push.syncError
    }

    /// 退出登录: the service forgets this phone for the account first, while the sign-in still works.
    func pushSignOut() async {
        guard services.push.wanted() else { return }
        pushForget()
        if let token = push.token { try? await client.pushUnregister(token: token) }
    }

    /// This phone's own half of signing out: 遥应通知 is no longer wanted here. After 删除账号 it is all there is to do:
    /// the relay deleted the account's phones and islands with it, and has no sign-in left to ask with.
    func pushForget() {
        push.syncError = nil
        push.note = nil
        services.push.setWanted(false)
        push.phase = .off
    }

    // MARK: A tapped notification

    /// A notification of 遥应's own was tapped: its conversation opens once the launch or a sign-in is done. A notice
    /// of a new assistant also brings its name and colour (`n`/`k`/`m`), kept for the island this phone may start
    /// before it has read the catalog (handoff 3.5).
    public func openNotification(_ target: PushTarget) {
        if target.sourceName != nil || target.tint != nil || target.markKey != nil {
            push.meta[target.app] = target
        }
        push.waiting = target
        resumeNotification()
    }

    /// Opens the tapped one when nothing else is under way and someone is signed in (RootView calls it again when
    /// the page's work is done or the screen changes).
    public func resumeNotification() {
        guard let target = push.waiting, !busy, screen != .launch, screen != .login, !fixture else { return }
        push.waiting = nil
        operation { [weak self] g in try await self?.openTarget(g, target) }
    }

    /// While 遥应 is in front showing this very conversation, its notification is not shown again.
    public func isShowing(_ target: PushTarget) -> Bool {
        foreground && screen == .reading && !expired && device?.id == target.device && app == target.app && chat?.id == target.chat
    }

    /// What the notices of these conversations ("codex:…") said was answered, goes on, or was looked at, here or on the
    /// computer: they go, as on Android. Only with 遥应 in front: closed, an app cannot take anything back by itself.
    func noticesPast(_ keys: Set<String>) {
        guard let device, !fixture, !keys.isEmpty, services.push.wanted() else { return }
        services.push.takeBack(Set(keys.map { device.id + "|" + $0 }))
    }

    /// The account must still have the computer; it must be online. Then the computer is used and the conversation
    /// opened, as 连接 and a row of the list would.
    func openTarget(_ g: Int, _ target: PushTarget) async throws {
        let account: Account
        do {
            account = try await client.account()
        } catch let failure as ServiceFailure where failure.status == 401 {
            push.waiting = target  // opened once signed in again
            throw failure
        }
        guard current(g) else { return }
        self.account = account
        guard let computer = account.devices.first(where: { $0.id == target.device }) else {
            if device == nil { screen = .devices }
            throw ReadFailure("这条通知来自别的账号的电脑，或者这台电脑已经移除。")
        }
        guard computer.connectable else {
            if device?.id != computer.id { screen = .devices }
            throw ReadFailure("电脑已离线，请稍后刷新。")
        }
        if device?.id != computer.id {
            let known = await cachedSources(scope: scope, device: computer.id)
            let stored = await rememberedListSource(scope: scope, device: computer.id)
            guard current(g) else { return }
            let filter = fittedListSource(stored ?? listSource, known: known, multi: agentCatalog.snapshotIfAny(for: computer.id)?.multiList ?? true)
            resetListRevision()
            device = nil
            chats = []
            clearReading()
            query = ""
            listCursor = nil
            listMore = false
            tree = [:]
            treeError = nil
            listSource = filter
            sources = SourceInfo(device: computer.id, apps: known, loading: true, cached: known != nil)
            treeTask?.cancel()
            treeMore = [:]
            treeAt = nil
            try await client.select(device: computer.id)
            guard current(g) else { return }
            device = computer
            loadTree(force: true)
            await persistSelection(scope: scope, device: computer.id)
            guard current(g) else { return }
        }
        useSource(target.app)
        try await readChat(g, Chat(id: target.chat, title: "对话"), activeReading: true)
    }
}
