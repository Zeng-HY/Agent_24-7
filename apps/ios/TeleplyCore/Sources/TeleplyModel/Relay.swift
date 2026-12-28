import Foundation

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
}

/// The manifest protocol this app speaks, and the tag every request to the service carries (handoff 3.1; Android
/// RelayApi.kt `TeleplyProtocol`: 2 and `android/<version>`). A computer without protocol 2 silently treats this as
/// protocol 1, as before: the three old assistants answer exactly as they did.
public enum TeleplyClient {
    public static let protocolVersion = 2
    /// "0.9.0": set once at launch from the app's own bundle (TeleplyApp sets it); tests leave it empty.
    nonisolated(unsafe) public static var version = ""
    /// The tag every request carries now, e.g. "ios/0.9.0" ("ios/?" when no version was set, as in tests).
    public static var tag: String { TeleplyClient.tag(version) }
    /// The same for any version, so the spelling can be tested without touching the value the app runs with.
    public static func tag(_ version: String) -> String { "ios/" + (version.isEmpty ? "?" : version) }
}

/// One call to the relay, built here and carried out by a RelayTransport (URLSession on the phone, a fake in
/// tests and the local demo).
public struct RelayRequest: Sendable, Equatable {
    public var method: HTTPMethod
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// Seconds the whole call may take (Android callTimeout: 40 s, longer for the slow routes).
    public var deadline: TimeInterval
    /// A file whose bytes are the body, sent with its length and never in chunks (the computer cannot read
    /// chunked bodies); the file stays where it is.
    public var upload: URL?

    public init(method: HTTPMethod, url: URL, headers: [String: String], body: Data? = nil, deadline: TimeInterval, upload: URL? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.deadline = deadline
        self.upload = upload
    }
}

public struct RelayResponse: Sendable, Equatable {
    public var status: Int
    /// Header names in lower case.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(_ text: String, status: Int = 200) -> RelayResponse {
        RelayResponse(status: status, headers: ["content-type": "application/json"], body: Data(text.utf8))
    }
}

public protocol RelayTransport: Sendable {
    func send(_ request: RelayRequest) async throws -> RelayResponse
}

/// A response read as it arrives: the live stream (GET /api/events).
public struct RelayStream: Sendable {
    public var status: Int
    public var chunks: AsyncThrowingStream<[UInt8], any Error>

    public init(status: Int, chunks: AsyncThrowingStream<[UInt8], any Error>) {
        self.status = status
        self.chunks = chunks
    }
}

public protocol RelayStreamingTransport: RelayTransport {
    func stream(_ request: RelayRequest) async throws -> RelayStream
}

/// A response written to a file instead of memory (GET /api/file). [file] is set for a 2xx answer and then
/// belongs to the caller; any other answer keeps its (short) body to say why.
public struct RelayDownload: Sendable {
    public var status: Int
    public var file: URL?
    public var body: Data

    public init(status: Int, file: URL? = nil, body: Data = Data()) {
        self.status = status
        self.file = file
        self.body = body
    }
}

/// Downloads to a file, at most [limit] bytes; a bigger file is refused rather than cut short, and one that came
/// short of its stated length too. [progress] hears the bytes so far and the whole (-1 when the answer does not say).
public protocol RelayFileTransport: RelayTransport {
    func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> RelayDownload
}

/// Builds requests the way the relay's guard wants them (relay_service.py): every call asks for JSON, a GET
/// carries no body and no Origin, a POST carries Origin equal to the service address. Only the sign-in's name
/// and value go out as a cookie. Nothing is followed or retried here; writes are never sent twice (Android
/// RelayApi). Computer routes go under /d/{32 hex}/; the source is passed with each call.
public struct RelayClient: Sendable {
    public static let jsonLimit = 8 * 1024 * 1024
    public static let defaultDeadline: TimeInterval = 40
    /// Seconds the computer may take: Claude's buttons wait for its window (web 65 s), archiving for its records.
    public static let slowRoutes: [String: TimeInterval] = [
        "console/sidechat/create": 100,
        "claude/next": 65, "claude/task": 65, "chat/archive": 65, "chat/rename": 65, "chat/unarchive": 95, "chat/delete": 125,
        "chat/archived": 25, "notify": 35, "notify/ntfy": 35, "notify/test": 35, "voice/tidy": 65, "status": 10,
        // 用量 (11-17): Codex's live read starts its own app-server, and one reset asks it twice.
        "usage": 45, "usage/codex-reset": 75,
    ]

    public let origin: ServiceOrigin
    public let transport: any RelayTransport
    public let vault: (any CookieVault)?
    let now: @Sendable () -> Date

    public init(origin: ServiceOrigin, transport: any RelayTransport, vault: (any CookieVault)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.origin = origin
        self.transport = transport
        self.vault = vault
        self.now = now
    }

    /// "/d/{device}{route}"; anything but a 32-hex computer id is refused before a request exists.
    public static func devicePath(_ device: String, _ route: String) throws -> String {
        guard device.utf8.count == 32, device.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            throw ReadFailure("电脑标识无效")
        }
        return "/d/\(device)\(route)"
    }

    /// Throws when the keychain cannot be read now (phone locked), so nothing goes out without the sign-in and
    /// a resulting 401 cannot sign the user out. Every call to the service also carries the protocol handshake
    /// (handoff 3.1): the computer then sends the new assistants and `/api/agents`, and an older one ignores both.
    func signed(_ headers: [String: String]) throws -> [String: String] {
        var headers = headers
        headers["X-Teleply-Protocol"] = String(TeleplyClient.protocolVersion)
        headers["X-Teleply-Client"] = TeleplyClient.tag
        if let header = try vault?.read(origin.key)?.header(at: now()) { headers["Cookie"] = header }
        return headers
    }

    public func get(_ path: String, query: [(String, String?)] = [], deadline: TimeInterval = defaultDeadline) throws -> RelayRequest {
        RelayRequest(method: .get, url: origin.url(path, query: query), headers: try signed(["Accept": "application/json"]), deadline: deadline)
    }

    /// The sign-in kept for this service, when the keychain can be read now: for a player that streams a file route
    /// itself and cannot carry this app's request headers (§6.2).
    public func sessionCookie(now: Date = Date()) -> SessionCookie? {
        try? vault?.read(origin.key)
    }

    public func post(_ path: String, json: JSONValue, query: [(String, String?)] = [], deadline: TimeInterval = defaultDeadline) throws -> RelayRequest {
        RelayRequest(method: .post, url: origin.url(path, query: query),
                     headers: try signed(["Accept": "application/json", "Content-Type": "application/json; charset=utf-8", "Origin": origin.header]),
                     body: try json.encoded(), deadline: deadline)
    }

    /// Sends; a status outside 2xx (redirects included) becomes a ServiceFailure, and a 401 forgets this service's
    /// sign-in only (another address keeps its own).
    public func send(_ request: RelayRequest) async throws -> RelayResponse {
        let response = try await transport.send(request)
        guard response.body.count <= Self.jsonLimit else { throw RelayError.tooLarge }
        if response.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status, body: response.body) }
        let path = request.url.path
        if ["/account/login", "/account/verify", "/account/reset"].contains(path) {
            try keepSignIn(response)
        } else if !["/account/logout", "/account/password", "/account/delete"].contains(path),
                  let header = response.headers["set-cookie"],
                  let cookie = SessionCookie.fromSetCookie(header, now: now()), let expiry = cookie.expires {
            // A late response must not restore a signed-out session or shorten a newer renewal.
            let previous = try vault?.read(origin.key)
            guard previous.map({ "\(SessionCookie.name)=\($0.value)" }) == request.headers["Cookie"],
                  previous?.expires.map({ $0 <= expiry }) ?? true else { return response }
            try vault?.write(origin.key, cookie)
        }
        return response
    }

    public func json(_ request: RelayRequest) async throws -> JSONValue {
        let response = try await send(request)
        do { return try JSONValue.parse(response.body) } catch { throw RelayError.unreadable }
    }

    // MARK: Account (no computer prefix)

    /// The service version and whether email sign-up and resets are open (web account page).
    public func accountConfig() async throws -> AccountConfig {
        AccountConfig(try await json(get("/account/config")))
    }

    /// POST /account/login; keeps the relay's `__Host-ar_account` from the answer. The password is not kept. [deadline]
    /// is the whole request's limit in seconds: 登录's second try on the other site waits 8 (AppModel.otherSiteDeadline).
    public func login(name: String, password: String, deadline: TimeInterval = defaultDeadline) async throws {
        _ = try await send(accountPost("/account/login", ["name": name, "password": password], deadline: deadline))
    }

    /// The relay reads an account request only as a JSON object of strings, of at most 8 KB (relay_service.data).
    static let accountBodyLimit = 8 * 1024

    /// A POST to an account route; one the relay would refuse as too big is refused here.
    func accountPost(_ path: String, _ fields: [String: String], deadline: TimeInterval = defaultDeadline) throws -> RelayRequest {
        let request = try post(path, json: .object(fields.mapValues { .string($0) }), deadline: deadline)
        guard (request.body?.count ?? 0) <= Self.accountBodyLimit else { throw ReadFailure("填的内容太长了，请检查后重试。") }
        return request
    }

    /// The sign-in from an answer that gives one (登录, and 验证 / 保存密码 with the code), kept for this service.
    func keepSignIn(_ response: RelayResponse) throws {
        guard let header = response.headers["set-cookie"], let cookie = SessionCookie.fromSetCookie(header, now: now()) else {
            throw ReadFailure("登录响应缺少有效的账号凭据")
        }
        try vault?.write(origin.key, cookie)
    }

    /// 退出登录: the service ends the sign-in, and it is dropped here either way.
    public func logout() async throws {
        defer { try? vault?.write(origin.key, nil) }
        _ = try await json(post("/account/logout", json: [:]))
    }

    public func voicePass(region: String?) async throws -> VoicePass {
        let fields = region.map { ["region": $0] } ?? [:]
        let reply = try await json(accountPost("/account/voice-pass", fields))
        guard let pass = VoicePass(reply) else { throw URLError(.badServerResponse) }
        return pass
    }

    public func account() async throws -> Account {
        let state = try await json(get("/account/state"))
        let devices = try state["devices"].array.map {
            Computer(id: try requiredString($0, "id"), label: $0["label"].string(), connectable: $0["connectable"].bool())
        }
        return Account(devices: devices, state: state)
    }

    /// Asks the relay to route to [device]; the answer must name exactly that computer's path.
    public func select(device: String) async throws {
        _ = try Self.devicePath(device, "")
        let result = try await json(post("/account/select", json: ["id": .string(device)]))
        guard result["url"].string() == "/d/\(device)/" else { throw ReadFailure("服务返回的电脑路径不匹配") }
    }

    public func renameDevice(_ device: String, label: String) async throws {
        _ = try Self.devicePath(device, "")
        _ = try await json(post("/account/rename", json: ["id": .string(device), "label": .string(label)]))
    }

    /// 移除: the computer loses remote access (its files stay).
    public func revokeDevice(_ device: String) async throws {
        _ = try Self.devicePath(device, "")
        _ = try await json(post("/account/revoke", json: ["id": .string(device)]))
    }

    // MARK: Reading a computer

    /// The assistants this computer offers (GET /api/agents, protocol 2): nil for an older computer that answers 404
    /// there, which keeps the app's own three (handoff 3.2; Android RelayApi.agents).
    public func agents(device: String) async throws -> [AgentInfo]? {
        try await agentsWithFlags(device: device)?.agents
    }

    /// The assistants this computer offers together with top-level capability flags such as `list_apps`.
    public func agentsWithFlags(device: String) async throws -> (agents: [AgentInfo], multiList: Bool)? {
        let path = try Self.devicePath(device, "/api/agents")
        do {
            let reply = try await json(get(path, deadline: 20))
            return (parseAgentsResponse(reply), parseListApps(reply))
        } catch let failure as ServiceFailure where failure.status == 404 {
            return nil
        }
    }

    public func status(device: String, list: Bool = false) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, "/api/status"),
                           query: [("list", list ? "1" : nil)], deadline: 10))
    }

    public func createSideChat(device: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, "/api/console/sidechat/create"), json: body, deadline: 100))
    }

    /// The web list (spec 4.1): [app] is "all" or one or more comma-joined sources; [sort] updated / created; [status]
    /// all / running / waiting / idle. Every row must belong to a source the computer named, and to [app] when it is
    /// filtered; an assistant this app does not know yet is a legal source too, drawn generically and read-only
    /// (handoff 3.2).
    public func chatList(device: String, app: String, query: String = "", cursor: String? = nil,
                         sort: String = "updated", status: String = "all", groupDelegated: Bool = false) async throws -> Page<Chat> {
        guard isValidListSource(app) else { throw ReadFailure("来源应用无效") }
        let page = try await json(get(Self.devicePath(device, "/api/chats"),
                                      query: [("app", app), ("limit", "40"), ("query", query), ("cursor", cursor), ("sort", sort), ("status", status), ("group_delegated", groupDelegated ? "1" : nil)]))
        let selected = listSourceIDs(app)
        let items = try page["items"].array.map { row -> Chat in
            let chat = try parseChat(row)
            guard isValidAgentId(chat.app), app == "all" || selected.contains(chat.app) else { throw ReadFailure("来源应用不匹配") }
            return chat
        }
        return Page(items: items, cursor: Self.cursor(page), hasMore: page["has_more"].bool())
    }

    // MARK: One assistant's own addresses (protocol 2; docs/adding-an-agent.md §四.3)

    /// "/api/agents/{id}/{sub}"; an id that is not one is refused before a request exists.
    public static func agentPath(_ agent: String, _ sub: String) throws -> String {
        guard isValidAgentId(agent) else { throw ReadFailure("来源应用无效") }
        return "/api/agents/\(agent)/\(sub)"
    }

    /// This conversation's state from the assistant's own address (GET /api/agents/<id>/state), within the timeout
    /// its manifest allows (`params.state_timeout_s`; handoff 3.4).
    public func directoryUsage(device: String, agent: String, live: Bool = false) async throws -> JSONValue {
        let route = try Self.agentPath(agent, "usage")
        return try await json(get(Self.devicePath(device, route),
                                  query: [("live", live ? "1" : "0")], deadline: 12))
    }

    public func agentState(device: String, agent: String, chat: String, fresh: Bool = true,
                           catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        let params = catalog.info(agent).params
        return try await json(get(Self.devicePath(device, try Self.agentPath(agent, "state")),
                                  query: [("id", chat), ("fresh", fresh ? "1" : nil)],
                                  deadline: TimeInterval(params.stateTimeoutS)))
    }

    /// A message to a new assistant (POST /api/agents/<id>/send): `id`, `request_id`, `text`, `intent` and the
    /// pictures' ids travel here; the computer queues it after the running turn.
    public func agentSend(device: String, agent: String, body: JSONValue,
                          catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "send")), json: body,
                            deadline: TimeInterval(catalog.info(agent).params.sendTimeoutS)))
    }

    public func agentFork(device: String, agent: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "fork")), json: body, deadline: 65))
    }

    public func agentStop(device: String, agent: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "stop")), json: body))
    }

    public func agentQueue(device: String, agent: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "queue")), json: body))
    }

    /// One phone approval or answer (POST /api/agents/<id>/answer; docs §五).
    public func agentAnswer(device: String, agent: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "answer")), json: body))
    }

    /// 电脑上打开 for a new assistant (POST /api/agents/<id>/open), within `params.open_timeout_s`.
    public func agentOpen(device: String, agent: String, chat: String,
                          catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "open")), json: ["id": .string(chat)],
                            deadline: TimeInterval(catalog.info(agent).params.openTimeoutS)))
    }

    /// A send's receipt (GET /api/agents/<id>/receipt): `state` plus what the assistant checked (`delivered`,
    /// `queued`, `stage`).
    public func agentReceipt(device: String, agent: String, chat: String, request: String) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, try Self.agentPath(agent, "receipt")),
                           query: [("id", chat), ("request_id", request)]))
    }

    /// The projects and models a new conversation of this assistant may start on (GET /api/agents/<id>/options).
    public func agentChoices(device: String, agent: String, chat: String) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, try Self.agentPath(agent, "choices")), query: [("id", chat)]))
    }

    public func agentChoose(device: String, agent: String, body: JSONValue) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "choose")), json: body))
    }

    public func agentOptions(device: String, agent: String) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, try Self.agentPath(agent, "options"))))
    }

    /// 创建并发送 for a new assistant (POST /api/agents/<id>/create), within `params.new_timeout_s`; the same
    /// request id creates only one conversation (docs §四.3).
    public func agentCreate(device: String, agent: String, body: JSONValue,
                            catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        try await json(post(Self.devicePath(device, try Self.agentPath(agent, "create")), json: body,
                            deadline: TimeInterval(catalog.info(agent).params.newTimeoutS)))
    }

    /// Where a new conversation stands (GET /api/agents/<id>/create/state?request_id=…).
    public func agentCreateState(device: String, agent: String, request: String) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, try Self.agentPath(agent, "create/state")),
                           query: [("request_id", request)]))
    }

    /// A picture for this assistant's conversation (POST /api/agents/<id>/upload), up to `params.max_image_bytes`.
    public func agentUpload(device: String, agent: String, chat: String, draft: Bool, name: String, file: URL, size: Int64,
                            catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        guard size > 0 else { throw ReadFailure("文件是空的，没有上传") }
        let params = catalog.info(agent).params
        guard size <= Int64(params.maxImageBytes) else {
            throw ReadFailure(Labels.english ? "The image is over \(params.maxImageBytes / (1024 * 1024)) MB and can’t be uploaded." : "图片超过 \(params.maxImageBytes / (1024 * 1024))MB，传不上去")
        }
        let request = RelayRequest(method: .post,
                                   url: origin.url(try Self.devicePath(device, try Self.agentPath(agent, "upload")),
                                                   query: [(draft ? "draft" : "id", chat), ("name", name)]),
                                   headers: try signed(["Accept": "application/json", "Content-Type": "application/octet-stream",
                                                        "Origin": origin.header]),
                                   deadline: 300, upload: file)
        return try await json(request)
    }

    /// A page of one conversation; title, folder, cwd, status and runtime (the context ring) travel as meta.
    public func history(device: String, app: String, chat: String, before: String? = nil, around: String? = nil) async throws -> Page<Message> {
        let page = try await json(get(Self.devicePath(device, "/api/chat"),
                                      query: [("app", app), ("id", chat), ("n", "60"), ("before", before), ("around", around), ("lite", "1")]))
        guard page["id"].string() == chat, page["app"].string() == app else { throw ReadFailure("对话身份不匹配") }
        var meta: [String: JSONValue] = [:]
        for key in ["title", "folder", "cwd", "status", "runtime", "turn_started", "turn_ended", "turn_status", "step", "parent", "parent_title", "kind", "branches", "branch_count"]
            where page.has(key) { meta[key] = page[key] }
        return Page(items: try page["messages"].array.map(parseMessage), cursor: Self.cursor(page), hasMore: page["has_more"].bool(),
                    hasNewer: page["has_newer"].bool(), reset: page["reset"].bool(), meta: .object(meta))
    }

    /// The whole of a message the page cut short (展开完整消息).
    public func message(device: String, app: String, chat: String, message: String) async throws -> Message {
        let found = try parseMessage(try await json(get(Self.devicePath(device, "/api/chat/message"),
                                                        query: [("app", app), ("id", chat), ("message", message)])))
        guard found.id == message else { throw ReadFailure("消息身份不匹配") }
        return found
    }

    /// 查找消息 inside one conversation.
    public func search(device: String, app: String, chat: String, query: String, cursor: String? = nil) async throws -> Page<Message> {
        let page = try await json(get(Self.devicePath(device, "/api/chat/search"),
                                      query: [("app", app), ("id", chat), ("query", query), ("cursor", cursor)]))
        let items = try page["items"].array.map { Message(id: try requiredString($0, "id"), role: $0["role"].string(), text: $0["snippet"].string()) }
        return Page(items: items, cursor: Self.cursor(page), hasMore: page["has_more"].bool())
    }

    /// The source's state. [fresh] reads the desktop now; without it the computer may answer from a read of the
    /// last 4 s (the web's state polls). Claude's read holds its window, so it gets 20 s. A new assistant (handoff
    /// 3.4) answers from its own address, within the timeout its manifest allows.
    public func control(device: String, app: String, chat: String, fresh: Bool = true,
                        catalog: AgentCatalogSnapshot = .current) async throws -> Control {
        let info = catalog.info(app)
        var state: JSONValue
        if !info.legacy || info.declaresFork || info.caps.fork {
            state = try await agentState(device: device, agent: app, chat: chat, fresh: fresh, catalog: catalog)
        } else {
            state = try await json(get(Self.devicePath(device, "/api/\(app)/state"),
                                       query: [("id", chat), ("fresh", fresh ? "1" : nil)],
                                       deadline: app == "claude" ? 20 : Self.defaultDeadline))
        }
        if app == "deepseek", case .object(var fields) = state {
            fields["queue_available"] = true
            state = .object(fields)
        }
        return parseControl(state)
    }

    // MARK: Acting on a computer

    /// The computer routes the phone calls besides reading (Android RelayApi DetailRoutes).
    public static let detailRoutes: Set<String> = [
        "console/layout", "console/sidechat/create",
        "chat/new/options", "chat/folders", "chat/new/draft", "chat/new", "chat/new/state", "chat/new/retry", "chat/new/references",
        "composer/references", "composer/commands", "files/places", "files/list", "files/image", "files/remove", "codex/remove-attachment", "codex/attachments",
        "chat/files", "chat/diff", "file/text", "file/meta", "file/zip", "deepseek/models", "deepseek/permissions", "deepseek/model", "deepseek/permission",
        "deepseek/answer", "deepseek/approval", "claude/catalog", "claude/setting", "claude/choose", "claude/menu", "claude/close-menu",
        "chat/projects", "chat/open", "chat/resolve", "claude/next", "claude/task", "chat/check", "chat/archive", "chat/rename", "chat/unarchive",
        "chat/delete", "chat/archived", "chats/children", "notify", "notify/ntfy", "notify/test", "voice/status", "voice/terms",
        "voice/terms/entry", "voice/terms/remove", "voice/terms/learn", "voice/tidy", "status", "usage", "usage/codex-reset",
    ]

    /// A computer route outside the read set (Android detail): a GET with [query] when there is no [body], a POST
    /// otherwise. Slow routes get their own deadline.
    public func detail(device: String, route: String, query: [(String, String?)] = [], body: JSONValue? = nil,
                       deadline requestedDeadline: TimeInterval? = nil) async throws -> JSONValue {
        guard Self.detailRoutes.contains(route) else { throw ReadFailure("当前服务不支持此功能") }
        let path = try Self.devicePath(device, "/api/" + route)
        let deadline = requestedDeadline ?? Self.slowRoutes[route] ?? Self.defaultDeadline
        if let body { return try await json(post(path, json: body, query: query, deadline: deadline)) }
        return try await json(get(path, query: query, deadline: deadline))
    }

    /// A send, stop, queue action or answer, the way each source takes it (Android RelayApi.command): DeepSeek
    /// names its routes and fields its own way; Claude sends through chat/send and does the rest with desktop
    /// tokens; Codex takes them as they are; a new assistant takes them at its own addresses (handoff 3.4).
    /// Posted once; never again by itself.
    public func command(device: String, app: String, route: String, body: JSONValue,
                        catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        guard ["send", "stop", "queue-action", "answer"].contains(route) else { throw ReadFailure("当前来源不支持操作") }
        guard catalog.isLegacy(app) else {
            switch route {
            case "send":
                return try await agentSend(device: device, agent: app, body: body, catalog: catalog)
            case "stop":
                return try await agentStop(device: device, agent: app, body: body)
            case "queue-action":
                var outgoing = body.object
                outgoing["item_id"] = .string(body["message_id"].string())
                outgoing["action"] = .string(body["action"].string() == "promote" ? "promote" : "remove")
                return try await agentQueue(device: device, agent: app, body: .object(outgoing))
            default:
                return try await agentAnswer(device: device, agent: app, body: body)
            }
        }
        switch app {
        case "deepseek":
            var outgoing = body.object
            let actual: String
            switch route {
            case "send":
                if body["intent"].string() == "auto" { outgoing["intent"] = "steer" }
                actual = "send"
            case "stop":
                outgoing["expected_turn"] = .string(body["turn_id"].string())
                actual = "stop"
            case "queue-action":
                // 立即补充 is "steer" for DeepSeek, 撤回 is "remove".
                outgoing["item_id"] = .string(body["message_id"].string())
                outgoing["action"] = .string(body["action"].string() == "promote" ? "steer" : "remove")
                actual = "queue"
            default:
                actual = route
            }
            let result = try await json(post(Self.devicePath(device, "/api/deepseek/" + actual), json: .object(outgoing)))
            guard route == "send", result["accepted"].bool(), case .object(var fields) = result else { return result }
            fields["delivery_state"] = .string(["queue", "after_turn"].contains(outgoing["intent"]?.string()) ? "queued" : "accepted")
            return .object(fields)
        case "claude":
            guard route == "send" else { throw ReadFailure("Claude 的停止与队列动作需使用当前桌面令牌") }
            var outgoing = body.object
            if body["intent"].string() == "after_turn" {
                // 遥应二代: only the assistant's own address keeps words until the turn is over; it needs no turn for that.
                outgoing.removeValue(forKey: "expected_turn")
                return try await json(post(Self.devicePath(device, "/api/agents/claude/send"), json: .object(outgoing)))
            }
            outgoing["app"] = "claude"
            return try await json(post(Self.devicePath(device, "/api/chat/send"), json: .object(outgoing)))
        default:
            return try await json(post(Self.devicePath(device, "/api/codex/" + route), json: body))
        }
    }

    /// A send's receipt by its request id (Codex, DeepSeek, Claude and a new assistant at its own address). 11-26:
    /// Claude's sends share Codex's delivery record on the computer, so its receipt can say `missing` too; it is served
    /// at the assistant's own address. An older computer without that address answers 404, and the caller falls back to
    /// Claude's own record (ChatModel.reconcile).
    public func receipt(device: String, app: String, chat: String, request: String,
                        catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        // A new assistant, and 11-26 Claude, answer at their own address.
        guard catalog.isLegacy(app), app != "claude" else {
            return try await agentReceipt(device: device, agent: app, chat: chat, request: request)
        }
        let response = try await json(get(Self.devicePath(device, "/api/\(app)/receipt"), query: [("id", chat), ("request_id", request)]))
        guard app == "deepseek", response["state"].string() != "unknown", case .object(var fields) = response else { return response }
        guard response["id"].string() == chat else { throw ReadFailure("回执会话身份不匹配") }
        fields["request_id"] = .string(request)
        return .object(fields)
    }

    /// 11-27 (S2; design §4.3, handoff 11-27 §6.4): 结束这条命令，马上插话 — the one command the source runs now is ended, and
    /// its turn goes on, so an interjection waiting for that command goes in as soon as it stops. Only Codex answers it
    /// yet, at the assistant's own address (`/api/agents/codex/kill-command`); the computer also keeps the old
    /// `/api/codex/kill-command`. A refusal is a 409 with the computer's own sentence and `not_submitted`, and then
    /// nothing was ended. Posted once, like a send.
    public func killCommand(device: String, app: String, chat: String, turn: String) async throws -> JSONValue {
        let body: JSONValue = ["id": .string(chat), "turn_id": .string(turn)]
        return try await json(post(Self.devicePath(device, try Self.agentPath(app, "kill-command")), json: body))
    }

    // MARK: Files and voice

    /// Pictures go up to 20 MB (the computer's limit), other files to 64 MiB: the relay takes no request bigger
    /// (relay_transport.py), so a bigger one is refused here with why instead of failing halfway.
    public static let imageLimit: Int64 = 20 * 1024 * 1024
    public static let fileLimit: Int64 = 64 * 1024 * 1024
    /// A file saved or opened elsewhere from the computer, at most (11-15: was 100 MB, user); what a bigger one says.
    public static let downloadLimit: Int64 = 500 * 1024 * 1024
    public static let tooLargeToDownload = "文件超过500MB，请在电脑上打开"
    /// A picture, a PDF or another file a file's page shows itself is shown up to 20 MB (web artifact-preview).
    public static let previewLimit: Int64 = 20 * 1024 * 1024
    /// §5.8: a picture's original may be this large in the viewer (past it the 2048 thumb is shown).
    public static let picturePreviewLimit: Int64 = 30 * 1024 * 1024
    /// §5.8: a PDF may be this large and still open on its page, kept on disk rather than in memory.
    public static let pdfPreviewLimit: Int64 = 100 * 1024 * 1024
    /// §5.8: a Word or Excel file may be this large to be drawn by the phone's own pages.
    public static let officePreviewLimit: Int64 = 30 * 1024 * 1024
    /// A thumbnail is a small WebP (§5.3); this only keeps a wrong answer from filling the phone.
    public static let thumbLimit: Int64 = 16 * 1024 * 1024

    /// A picture (codex/upload) or another file (files/upload) for [app]'s conversation [chat], or for a new
    /// conversation's draft by its request id ([draft]), sent from [file] with its length (Android uploadStream).
    /// A new assistant takes pictures at its own upload address, up to the size its manifest allows (handoff 3.4).
    public func upload(device: String, app: String, chat: String, draft: Bool, name: String, file: URL, size: Int64, image: Bool,
                       catalog: AgentCatalogSnapshot = .current) async throws -> JSONValue {
        guard size > 0 else { throw ReadFailure("文件是空的，没有上传") }
        if !catalog.isLegacy(app), image {
            return try await agentUpload(device: device, agent: app, chat: chat, draft: draft, name: name, file: file,
                                         size: size, catalog: catalog)
        }
        guard size <= (image ? Self.imageLimit : Self.fileLimit) else {
            throw ReadFailure(image ? "图片超过 20MB，传不上去" : "文件超过 64MB，中转一次最多传 64MB")
        }
        let path = try Self.devicePath(device, image ? "/api/codex/upload" : "/api/files/upload")
        let request = RelayRequest(method: .post, url: origin.url(path, query: [("app", app), (draft ? "draft" : "id", chat), ("name", name)]),
                                   headers: try signed(["Accept": "application/json", "Content-Type": "application/octet-stream", "Origin": origin.header]),
                                   deadline: 300, upload: file)
        return try await json(request)
    }

    /// One of a conversation's files (GET /api/file), or a computer file by its ticket (pc.…), to a file on this
    /// phone, at most [downloadLimit]; the caller owns it. [progress] hears the bytes so far and the whole.
    public func download(device: String, app: String, chat: String, file: String,
                         progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> URL {
        guard let files = transport as? any RelayFileTransport else { throw ReadFailure("当前服务不支持下载文件") }
        var request = try get(Self.devicePath(device, "/api/file"), query: [("app", app), ("id", chat), ("file", file)], deadline: 300)
        request.headers["Accept"] = "*/*"
        let answer = try await files.download(request, limit: Self.downloadLimit, progress: progress)
        if answer.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(answer.status), let saved = answer.file else { throw ServiceFailure(status: answer.status, body: answer.body) }
        return saved
    }

    /// A picture the computer kept of a send (GET /api/codex/image by its id; [small]: its copy of at most 320 px), to
    /// a file on this phone; the caller owns it.
    public func sentPicture(device: String, id: String, small: Bool) async throws -> URL {
        guard let files = transport as? any RelayFileTransport else { throw ReadFailure("当前服务不支持下载文件") }
        var request = try get(Self.devicePath(device, "/api/codex/image"), query: [("thumb", small ? "1" : nil), ("id", id)], deadline: small ? 40 : 120)
        request.headers["Accept"] = "*/*"
        let answer = try await files.download(request, limit: Self.downloadLimit, progress: nil)
        if answer.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(answer.status), let saved = answer.file else { throw ServiceFailure(status: answer.status, body: answer.body) }
        return saved
    }

    /// A file's thumbnail for an answer, its file strip or the viewer (GET /api/file/thumb, file-preview design §5.3):
    /// `app`, the conversation's id, the file's id, a width the computer accepts (320, 640, 1280, 2048, 4096) and its
    /// `v`, so an address never changes content. Its bytes; nothing is written here.
    public func thumb(device: String, app: String, chat: String, file: String, width: Int, version: String) async throws -> Data {
        var request = try get(Self.devicePath(device, "/api/file/thumb"),
                              query: [("app", app), ("id", chat), ("file", file), ("w", "\(width)"),
                                      ("v", version.isEmpty ? nil : version)], deadline: 60)
        request.headers["Accept"] = "*/*"
        let response = try await transport.send(request)
        if response.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status, body: response.body) }
        guard response.body.count <= Self.thumbLimit else { throw ReadFailure(Labels.english ? "Thumbnail too large" : "缩略图太大") }
        return response.body
    }

    /// A same-folder resource a Markdown or HTML file names (GET /api/file/resource, §5.6): the computer checks that
    /// the path is inside the page's folder, and returns the file's bytes. 404 means an older computer, whose page falls
    /// back to the conversation's file list.
    public func resourceData(device: String, app: String, chat: String, file: String, path: String,
                             limit: Int64 = 8 * 1024 * 1024) async throws -> Data {
        var request = try get(Self.devicePath(device, "/api/file/resource"),
                              query: [("app", app), ("id", chat), ("file", file), ("path", path),
                                      ("protocol", String(TeleplyClient.protocolVersion))], deadline: 60)
        request.headers["Accept"] = "*/*"
        let response = try await transport.send(request)
        if response.status == 401 { try? vault?.write(origin.key, nil) }
        guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status, body: response.body) }
        guard response.body.count <= limit else { throw ReadFailure(Labels.english ? "This file is too large" : "这个文件太大") }
        return response.body
    }

    /// A zip's listing (GET /api/file/zip, §5.7): names, sizes and folders, never the archive's bytes.
    public func zip(device: String, app: String, chat: String, file: String) async throws -> JSONValue {
        try await detail(device: device, route: "file/zip", query: [("app", app), ("id", chat), ("file", file)])
    }

    /// The computer's voice service (web voice-ui.js): raw audio up, recognised text back. A whole recording, or the
    /// end of one, waits for recognition (and 整理) on the computer.
    public static let voiceRoutes: Set<String> = ["voice", "voice/stream/start", "voice/stream/chunk", "voice/stream/end", "voice/stream/cancel", "voice/stream/cloud"]

    public func voice(device: String, route: String, query: [(String, String?)] = [], audio: Data = Data(), type: String = "application/octet-stream") async throws -> JSONValue {
        guard Self.voiceRoutes.contains(route) else { throw ReadFailure("当前服务不支持此功能") }
        let slow = route == "voice" || route == "voice/stream/end" || route == "voice/stream/cloud"
        let request = RelayRequest(method: .post, url: origin.url(try Self.devicePath(device, "/api/" + route), query: query),
                                   headers: try signed(["Accept": "application/json", "Content-Type": type, "Origin": origin.header]),
                                   body: audio, deadline: slow ? 125 : 35)
        return try await json(request)
    }

    /// The sidebar tree (GET /api/chat/projects): apps → projects → conversations. Only the apps this computer
    /// has are in it, so it also says which source chips to show (spec 4.1, 0.8).
    public func projects(device: String) async throws -> JSONValue {
        try await json(get(Self.devicePath(device, "/api/chat/projects")))
    }

    /// The live stream of one conversation, checked frame by frame; it ends with an error when the connection
    /// closes, so the caller reconnects for a new snapshot.
    public func events(device: String, app: String, chat: String) throws -> AsyncThrowingStream<LiveFrame, any Error> {
        guard let streaming = transport as? any RelayStreamingTransport else { throw ReadFailure("当前服务不支持实时连接") }
        var request = try get(Self.devicePath(device, "/api/events"),
                              query: [("app", app), ("id", chat), ("lite", "1"),
                                      ("protocol", String(TeleplyClient.protocolVersion)), ("client", TeleplyClient.tag)])
        request.headers["Accept"] = "text/event-stream"
        let opening = request, vault = vault, key = origin.key
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let response = try await streaming.stream(opening)
                    if response.status == 401 { try? vault?.write(key, nil) }
                    guard (200..<300).contains(response.status) else { throw ServiceFailure(status: response.status) }
                    var parser = ServerSentEventParser()
                    var reducer = StreamReducer(chat: chat, app: app)
                    for try await chunk in response.chunks {
                        for event in try parser.feed(chunk) {
                            if let frame = try reducer.accept(JSONValue.parse(Data(event.data.utf8))) { continuation.yield(frame) }
                        }
                    }
                    continuation.finish(throwing: ReadFailure("实时连接已关闭"))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func cursor(_ page: JSONValue) -> String? {
        let next = page["next_cursor"].string()
        return next.isEmpty ? nil : next
    }
}

/// The apps of a sidebar tree, each group one app this computer has: every legal id it names, in the catalog's order,
/// an assistant the catalog does not know last (handoff 3.2; Android `isValidAgentId` + catalog order).
public func treeApps(_ tree: JSONValue, catalog: AgentCatalogSnapshot = .builtin) -> [String] {
    var found: [String] = []
    for group in tree["apps"].array {
        let id = group["app"].string()
        guard isValidAgentId(id), !found.contains(id) else { continue }
        found.append(id)
    }
    let order = catalog.order
    return found.enumerated().sorted { left, right in
        let a = order.firstIndex(of: left.element) ?? Int.max
        let b = order.firstIndex(of: right.element) ?? Int.max
        return a == b ? left.offset < right.offset : a < b
    }.map(\.element)
}

public enum RelayError: Error, Sendable, Equatable {
    case tooLarge
    case unreadable

    public var message: String {
        switch self {
        case .tooLarge: return "内容过大，请缩小读取范围"
        case .unreadable: return "服务返回的内容读不出来，请稍后重试。"
        }
    }
}

/// An answer outside 2xx, with the computer's own error text when it gave one (Android ServiceFailure).
/// [draft] is the text found in Claude's box on the computer when that turned a send away (desktop_draft).
/// [retryAfter] is the seconds the relay says to wait when it limits a request (429), 0 otherwise.
public struct ServiceFailure: Error, Sendable, Equatable {
    public let status: Int
    public let code: String
    public let detail: String
    public let notSubmitted: Bool
    public let draft: String
    public let retryAfter: Int
    public let imageModels: JSONValue
    public private(set) var voiceResets = ""
    /// The whole refusal as the computer wrote it (Desk.swift): why, and what stands there now instead.
    public private(set) var answer: JSONValue = .null

    /// The same refusal: what the fields say; [answer] only repeats them.
    public static func == (a: ServiceFailure, b: ServiceFailure) -> Bool {
        a.status == b.status && a.code == b.code && a.detail == b.detail && a.notSubmitted == b.notSubmitted && a.draft == b.draft
            && a.retryAfter == b.retryAfter && a.imageModels == b.imageModels && a.voiceResets == b.voiceResets
    }

    public init(status: Int, code: String = "", detail: String = "", notSubmitted: Bool = false, draft: String = "", retryAfter: Int = 0, imageModels: JSONValue = .null) {
        self.status = status
        self.code = code
        self.detail = detail
        self.notSubmitted = notSubmitted
        self.draft = draft
        self.retryAfter = retryAfter
        self.imageModels = imageModels
    }

    public init(status: Int, body: Data) {
        let error = (try? JSONValue.parse(body)) ?? .null
        self.init(status: status, code: error["code"].string(), detail: error["error"].string(),
                  notSubmitted: error["not_submitted"].bool(), draft: error["draft"].string(), retryAfter: max(0, error["retry_after"].int()),
                  imageModels: error["image_models"])
        voiceResets = error["resets"].string()
        answer = error
    }

    /// 账号或密码错误 from POST /account/login (shared contract 12-07, item 7): the relay's code "bad_login", or, from a
    /// relay that does not send that code yet, HTTP 400 with exactly those words.
    public var isBadLogin: Bool {
        code == "bad_login" || (status == 400 && detail == "账号或密码错误")
    }

    public var message: String {
        let english = Labels.english
        if status == 401 { return english ? "Your session has expired. Sign in again; your reading position is saved." : "登录已失效，请重新登录；当前阅读位置已保留。" }
        if (status == 409 && code == "device_offline") { return english ? "The computer is offline. Refresh the computer list later." : "电脑已离线，请稍后刷新电脑列表。" }
        if status == 403 { return english ? "The service refused access. Check the service address or the account’s permissions." : "服务拒绝访问，请核对服务地址或账号权限。" }
        if status == 404 { return english ? "That record or computer is no longer available. Refresh the list." : "记录或电脑已不可用，请刷新列表。" }
        if (300...399).contains(status) { return english ? "The service redirected. Enter the correct HTTPS service address in Settings." : "服务返回了跳转，请在设置中填写正确的 HTTPS 服务地址。" }
        let shown = String(detail.prefix(500))
        if shown.isEmpty && (500...599).contains(status) {
            return english ? "Something went wrong on the server. Please try again later." : "服务器出错了，请稍后再试。"
        }
        if shown.isEmpty && status == 429 {
            return english ? "Too many requests. Please try again later." : "操作太频繁，请稍后再试。"
        }
        return shown.isEmpty ? (english ? "Request failed (HTTP \(status)). Check and try again." : "请求失败（HTTP \(status)），请核对后重试。") : shown
    }
}
