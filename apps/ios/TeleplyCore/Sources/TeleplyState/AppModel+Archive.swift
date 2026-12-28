import Foundation
import TeleplyModel

/// The bar under the list after a swipe (web .undo-bar): 对话已归档 with 撤销; [waiting] while Claude still reads it
/// back from its desktop. [serial] tells one archive's bar from the next.
public struct ArchiveUndo: Equatable, Sendable {
    public var chat: Chat
    public var index: Int
    public var waiting: Bool
    public var serial: Int
}

/// What one computer's voice was last found to do, and when it was asked (ms since 1970).
struct VoiceRouteDecision {
    var route: VoiceRoute
    var asked: Int64
}

/// 左滑归档, 撤销 and 已归档对话 (spec 4.1, 4.6; web archive-ui.js; Android ReaderViewModel): the archive is made on
/// the computer; the row leaves the list at once and comes back if the computer says no.
extension AppModel {
    /// Archives [chat] on the computer. A running conversation is refused here, as the computer would; so is one whose
    /// assistant cannot archive (handoff 3.3: the swipe is only there when the manifest allows it).
    public func archive(_ chat: Chat) {
        guard let device, !chat.group, chat.kind.isEmpty, catalog.can(chat.app, { $0.archive }) else { return }
        if chat.status == "running" {
            notice = "这个对话正在运行，先停止这一轮再归档"
            return
        }
        let key = rowKey(chat)
        let index = max(0, chats.firstIndex { rowKey($0) == key } ?? 0)
        undoSerial += 1
        let serial = undoSerial
        hidden.insert(key)
        promotions[key] = nil
        chats.removeAll { rowKey($0) == key }
        undo = ArchiveUndo(chat: chat, index: index, waiting: chat.app == "claude", serial: serial)
        let client = client
        archiving[key] = Task { [weak self] in
            do {
                _ = try await client.detail(device: device.id, route: "chat/archive", body: ["app": .string(chat.app), "id": .string(chat.id)])
                guard let self else { return true }
                if self.undo?.serial == serial { self.undo?.waiting = false }
                self.loadTree(force: true)
                self.archiving[key] = nil
                return true
            } catch {
                guard let self else { return false }
                self.comeBack(chat, at: index)
                if self.undo?.serial == serial { self.undo = nil }
                self.notice = (chat.app == "claude" ? "Claude：" : "没归档：") + describe(error)
                self.archiving[key] = nil
                return false
            }
        }
    }

    func comeBack(_ chat: Chat, at index: Int) {
        let key = rowKey(chat)
        hidden.remove(key)
        guard !chats.contains(where: { rowKey($0) == key }) else { return }
        chats.insert(chat, at: min(max(0, index), chats.count))
    }

    /// 撤销: back on the list at once, then restored on the computer once its archive is done.
    public func undoArchive() {
        guard let undo, !undo.waiting, let device else { return }
        self.undo = nil
        comeBack(undo.chat, at: undo.index)
        let key = rowKey(undo.chat)
        let pending = archiving[key]
        let client = client
        restoring = Task { [weak self] in
            if let pending, await pending.value == false { return }
            do {
                _ = try await client.detail(device: device.id, route: "chat/unarchive", body: ["app": .string(undo.chat.app), "id": .string(undo.chat.id)])
                self?.loadTree(force: true)
                self?.notice = "已恢复"
            } catch {
                guard let self else { return }
                self.hidden.insert(key)
                self.chats.removeAll { rowKey($0) == key }
                self.notice = (undo.chat.app == "claude" ? "Claude：" : "没恢复：") + describe(error)
            }
        }
    }

    /// Waits for the archives and the restore under way (tests).
    func settleArchives() async {
        for archive in Array(archiving.values) { _ = await archive.value }
        await restoring?.value
    }

    /// The bar's six seconds are up (not while Claude still reads the archive back).
    public func dropUndo(_ serial: Int) {
        if let undo, undo.serial == serial, !undo.waiting { self.undo = nil }
    }

    /// A conversation restored from 已归档对话: back on the list.
    public func restored(app: String, id: String) {
        hidden.remove(app + ":" + id)
        loadTree(force: true)
        if listShown { searchChats(query) }
    }

    /// The computer's voice service (web voice-ui.js): audio up, words back.
    public func voiceCall(_ route: String, query: [(String, String?)] = [], audio: Data = Data(), type: String = "application/octet-stream") async throws -> JSONValue {
        guard let device else { throw ReadFailure("先选择一台电脑") }
        return try await client.voice(device: device.id, route: route, query: query, audio: audio, type: type)
    }

    public var voiceDictionary: VoiceDictionary? {
        guard let termCache, termCache.scope == scope, termCache.device == device?.id else { return nil }
        return termCache.dictionary
    }

    /// GET and the three dictionary writes share one snapshot with both recognisers.
    @discardableResult
    public func loadVoiceDictionary(_ route: String = "voice/terms", body: JSONValue? = nil,
                                    deadline: TimeInterval? = nil) async throws -> VoiceDictionary {
        guard let id = device?.id else { throw ReadFailure("先选择一台电脑") }
        let owner = scope
        let generation = clientGeneration
        let revision = termRevision
        let relay = client
        var reply = try await relay.detail(device: id, route: route, body: body, deadline: deadline)
        // Old raw saves and dismissals only acknowledge the write.
        if body != nil && !reply.has("text") {
            guard generation == clientGeneration, owner == scope, id == device?.id else { throw CancellationError() }
            reply = try await relay.detail(device: id, route: "voice/terms")
        }
        guard generation == clientGeneration, owner == scope, id == device?.id else { throw CancellationError() }
        if body == nil, revision != termRevision, let voiceDictionary { return voiceDictionary }
        guard case .string = reply["text"] else { throw URLError(.cannotParseResponse) }
        let dictionary = VoiceDictionary(reply)
        if body != nil { termRevision += 1 }
        termCache = (owner, id, dictionary)
        termReadAt = Date()
        return dictionary
    }

    /// How this computer's voice goes (handoff iOS 语音 §2.1), asked at most once a minute per computer. Only a 404
    /// means the computer has its voice turned off; a network failure falls back to the iPhone's words and then the
    /// computer's transcript, which cannot lose them, and is asked again next time.
    public func voiceRoute(force: Bool = false) async -> VoiceRoute {
        if cloudVoiceAvailable { return .cloud }
        return await computerVoiceRoute(force: force)
    }

    /// Recheck expiry and the switch at touch-down, even if the view still shows yesterday's decision.
    public func recordingRoute(known: VoiceRoute) -> VoiceRoute {
        if cloudVoiceAvailable { return .cloud }
        if known != .cloud { return known }
        guard let id = device?.id else { return .phone }
        return voiceRoutes[id]?.route ?? .phoneThenComputer
    }

    public var proVoiceAvailable: Bool {
        account?.hasProVoice(enabled: voiceEnabled, now: Double(services.now()) / 1000) == true
    }

    public var cloudVoiceAvailable: Bool {
        !fixture && !expired && !useComputerVoice && proVoiceAvailable
    }

    public func refreshVoiceUsage() async {
        guard account != nil, voiceEnabled || fixture else { return }
        let epoch = passEpoch
        guard let latest = try? await client.account(), passEpoch == epoch else { return }
        account = latest
    }

    func resetVoicePass() {
        passEpoch += 1
        voicePassRequest?.cancel()
        voicePassRequest = nil
        cachedVoicePass = nil
        voiceRenewal?.cancel()
        voiceRenewal = nil
    }

    func requestVoiceRenewal(force: Bool = false) {
        guard foreground, cloudVoiceAvailable else { return }
        let epoch = passEpoch
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await obtainVoicePass(force: force)
            } catch {
                guard passEpoch == epoch, foreground, cloudVoiceAvailable else { return }
                voiceRenewal?.cancel()
                voiceRenewal = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.requestVoiceRenewal(force: true)
                }
            }
        }
    }

    public func obtainVoicePass(force: Bool = false) async throws -> VoicePass {
        guard cloudVoiceAvailable else { throw CancellationError() }
        let now = Double(services.now()) / 1000
        if let request = voicePassRequest {
            let epoch = passEpoch
            let pass = try await request.value
            guard epoch == passEpoch, cloudVoiceAvailable, pass.expiry > now else { throw CancellationError() }
            return pass
        }
        if !force, let pass = cachedVoicePass, pass.fresh(now: now) {
            scheduleVoiceRenewal(pass, now: now)
            return pass
        }
        if force { cachedVoicePass = nil }
        let epoch = passEpoch
        let request = Task { [client] in
            try await client.voicePass(region: Locale.current.region?.identifier)
        }
        voicePassRequest = request
        defer { if epoch == passEpoch { voicePassRequest = nil } }
        let pass = try await request.value
        guard epoch == passEpoch, cloudVoiceAvailable, pass.expiry > now else { throw CancellationError() }
        cachedVoicePass = pass
        warmVoiceHost(pass.url, at: .now)
        scheduleVoiceRenewal(pass, now: now)
        return pass
    }

    func warmVoiceHost(_ endpoint: URL, at now: ContinuousClock.Instant) {
        guard let host = endpoint.host?.lowercased() else { return }
        if let last = voiceWarmTimes[host], last.duration(to: now) < .seconds(300) { return }
        var health = URLComponents()
        health.scheme = "https"
        health.host = host
        health.path = "/healthz"
        guard let url = health.url else { return }
        voiceWarmTimes[host] = now
        warmVoiceServer(url)
    }

    private func scheduleVoiceRenewal(_ pass: VoicePass, now: Double) {
        voiceRenewal?.cancel()
        if foreground {
            let delay = min(900, max(10, pass.expiry - now - 179))
            voiceRenewal = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.requestVoiceRenewal(force: true)
            }
        }
    }

    public func computerVoiceRoute(force: Bool = false) async -> VoiceRoute {
        guard let id = device?.id else { return .phone }
        if !force, let known = voiceRoutes[id], services.now() - known.asked < 60_000 { return known.route }
        do {
            let status = try await deviceCall("voice/status")
            let route = TeleplyModel.voiceRoute(status: status)
            voiceRoutes[id] = VoiceRouteDecision(route: route, asked: services.now())
            return route
        } catch let failure as ServiceFailure where failure.status == 404 {
            voiceRoutes[id] = VoiceRouteDecision(route: .phone, asked: services.now())
            return .phone
        } catch {
            return .phoneThenComputer
        }
    }

    /// The computer's transcription answered 404: its voice is off. This computer is remembered as such, unless a
    /// fresher answer has replaced what [route] was asked for.
    public func forgetVoiceRoute(_ route: VoiceRoute) {
        guard let id = device?.id else { return }
        if let known = voiceRoutes[id], known.route != route { return }
        voiceRoutes[id] = VoiceRouteDecision(route: .phone, asked: services.now())
    }

    /// Whether this computer has its voice service on, for callers that only need that much; how voice goes is
    /// [voiceRoute]'s.
    public func voiceAvailable() async -> Bool { await voiceRoute() != .phone }

    /// A request to the computer in use from a settings page: archived conversations, notifications, voice.
    public func deviceCall(_ route: String, query: [(String, String?)] = [], body: JSONValue? = nil) async throws -> JSONValue {
        guard let device else { throw ReadFailure("先选择一台电脑") }
        return try await client.detail(device: device.id, route: route, query: query, body: body)
    }
}
