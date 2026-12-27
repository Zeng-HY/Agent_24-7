import Foundation
import Synchronization
import TeleplyModel

private final class DemoTitles: Sendable {
    let values = Mutex<[ChatKey: String]>([:])
}

/// The local demo's service (spec 4.6 本地示例; Android FixtureApi), answering the same routes as the relay so the
/// app's own request and parsing code runs on it. Never contacts a service and never sees real credentials.
/// 示例网络 slows or breaks only computer routes (/d/…); the account service answers at once, as on Android.
public struct DemoTransport: RelayFileTransport {
    /// The whole demo service down, for the launch page's "连不上服务器" screenshots.
    public struct Unreachable: Error {}
    /// 示例网络 → 断开: the computer cannot be reached (Android: IOException).
    public struct Offline: UserFacingError {
        public var message: String { "连不上电脑（本地示例：网络已断开）" }
    }

    private let titles = DemoTitles()
    public let world: DemoWorld
    public var delay: Duration
    public var unreachable: Bool

    public init(world: DemoWorld = DemoWorld(), delay: Duration = .zero, unreachable: Bool = false) {
        self.world = world
        self.delay = delay
        self.unreachable = unreachable
    }

    public func send(_ request: RelayRequest) async throws -> RelayResponse {
        if delay > .zero { try await Task.sleep(for: delay) }
        if unreachable { throw Unreachable() }
        let path = request.url.path
        let query = Self.query(request.url)
        // Voice posts audio, not JSON: its body reads as nothing here.
        let body = request.body.flatMap { try? JSONValue.parse($0) } ?? [:]
        if path.hasPrefix("/account/") { return account(request.method, path, body) }
        guard path.hasPrefix("/d/"), path.count > 35 else { return Self.notFound }
        let device = String(path.dropFirst(3).prefix(32))
        let route = String(path.dropFirst(35))
        let network = world.network
        if network == .offline { throw Offline() }
        if network.delay > .zero { try await Task.sleep(for: network.delay) }
        // 11-17 scroll probe (-TeleplyDemoLive): the 200-message conversation reads in 1.5 s, as a real one takes a
        // moment, so the page is drawn before its messages arrive — the order the user's iPhone showed.
        if Self.liveProbe, route == "/api/chat", query["id"] == "performance", query["before"] == nil {
            try await Task.sleep(for: .milliseconds(1_500))
        }
        if let file = request.upload { return uploaded(route, query, file) }
        return computer(device, route, query, request.method, body)
    }

    static let liveProbe = ProcessInfo.processInfo.arguments.contains("-TeleplyDemoLive")

    /// A conversation's file as the demo computer has it: the fixed picture, the Word file, or a line of text. A picture
    /// sent with a message (/api/codex/image) is the fixed picture too.
    public func download(_ request: RelayRequest, limit: Int64, progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> RelayDownload {
        if delay > .zero { try await Task.sleep(for: delay) }
        let network = world.network
        if network == .offline { throw Offline() }
        if network.delay > .zero { try await Task.sleep(for: network.delay) }
        let path = request.url.path
        let file = path.hasSuffix("/api/codex/image") ? "fixture-png" : Self.query(request.url)["file"] ?? ""
        let sample = path.hasPrefix("/d/" + DemoData.computerA + "/") ? world.desk?.file(file) : nil
        let bytes: Data = switch file {
        case _ where sample != nil: sample ?? Data()
        case "fixture-png": Data(base64Encoded: DemoData.png) ?? Data()
        case "fixture-docx", "fixture-report", "fixture-office-mid": DemoData.docx
        case "store-md" where world.store != nil: Data((world.store?.fileText ?? "").utf8)
        case "fixture-download": Data(DemoData.computerFile.utf8)
        // 文件预览示例's own files: pictures are the fixed PNG, the PDF a one-page one, the spreadsheet the fixed
        // workbook, and the R script and the note read here.
        case "fp-chart", "fp-logo", "fp-shot-1", "fp-shot-2": Data(base64Encoded: DemoData.png) ?? Data()
        case "fp-contract": Data(base64Encoded: DemoData.pdf, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-pages": Data(base64Encoded: DemoMedia.pagesPDF, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-huge": Data(base64Encoded: DemoMedia.hugePNG, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-gif": Data(base64Encoded: DemoMedia.animationGIF, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-budget": Data(base64Encoded: DemoData.xlsx, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-run", "fp-analysis": Data(DemoData.previewSource.utf8)
        case "fp-report": Data(DemoData.previewReport.utf8)
        case "fp-longlog": Data(DemoData.previewLongLog.utf8)
        case "fp-heavy-docx": Data(DemoData.heavyDocx.utf8)
        case "fp-heavy-pdf": Data(base64Encoded: DemoData.pdf, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-csv": Data(DemoData.previewCSV.utf8)
        case "fp-markdown": Data(DemoData.previewMarkdown.utf8)
        case "fp-html": Data(DemoData.previewHTML.utf8)
        case "fp-audio": Data(base64Encoded: DemoMedia.silentMP3, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-video": Data(base64Encoded: DemoMedia.clipMP4, options: .ignoreUnknownCharacters) ?? Data()
        case "fp-zip": Data(base64Encoded: DemoMedia.demoZIP, options: .ignoreUnknownCharacters) ?? Data()
        default: Data(DemoData.textFile(file).utf8)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("teleply-demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = folder.appendingPathComponent("download")
        try bytes.write(to: saved)
        progress?(Int64(bytes.count), Int64(bytes.count))
        return RelayDownload(status: 200, file: saved)
    }

    /// A picture or file taken by the demo computer: its record, as the computer answers (Android FixtureApi upload).
    /// The fake testing helper's own addresses (handoff 3.7; agents/testing.py): its state and its one generic card,
    /// its sends and receipts, stop, answer, the three new-conversation steps, and its upload.
    func agentRoute(_ route: String, _ query: [String: String], _ method: HTTPMethod, _ body: JSONValue) -> RelayResponse {
        let sub = String(route.dropFirst("/api/agents/testing/".count))
        if method == .get {
            switch sub {
            case "state": return Self.json(world.testingState(query["id"] ?? ""))
            case "receipt": return Self.json(world.testingReceipt(query["request_id"] ?? ""))
            case "choices" where world.testingChoicesAvailable:
                let selected = world.state.withLock { $0.testingSelections[query["id"] ?? ""] ?? [:] }
                return Self.json(world.testingChoices(selected))
            case "options": return Self.json(world.testingOptions())
            case "create/state": return Self.json(world.testingCreateState(query["request_id"] ?? ""))
            default: return Self.notFound
            }
        }
        let reply: (status: Int, reply: JSONValue)
        switch sub {
        case "send": reply = world.testingSend(body)
        case "stop": reply = world.testingStop(body)
        case "answer": reply = world.testingAnswer(body)
        case "fork": reply = world.testingFork(body)
        case "choose" where world.testingChoicesAvailable: reply = world.testingChoose(body)
        case "create": reply = world.testingCreate(body)
        default: return Self.notFound
        }
        return Self.json(reply.reply, status: reply.status)
    }

    func uploaded(_ route: String, _ query: [String: String], _ file: URL) -> RelayResponse {
        let testing = route == "/api/agents/testing/upload"
        guard route == "/api/codex/upload" || route == "/api/files/upload" || testing else { return Self.notFound }
        let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let name = query["name"] ?? "文件"
        let image = route == "/api/codex/upload" || testing
        return Self.json(["id": .string(UUID().uuidString.lowercased()), "kind": "file",
                          "app": .string(testing ? "testing" : image ? query["app"] ?? "codex" : "pc"),
                          "name": .string(name), "path": .string("D:/fixture/" + name),
                          "original_size": .number(Double(size)), "size": .number(Double(size))])
    }

    static let notFound = RelayResponse.json(#"{"error":"本地示例没有这个地址"}"#, status: 404)

    static func query(_ url: URL) -> [String: String] {
        var values: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { values[item.name] = item.value ?? "" }
        return values
    }

    static func json(_ value: JSONValue, status: Int = 200) -> RelayResponse {
        RelayResponse(status: status, headers: ["content-type": "application/json"], body: (try? value.encoded()) ?? Data("{}".utf8))
    }

    // MARK: The account service

    func account(_ method: HTTPMethod, _ path: String, _ body: JSONValue) -> RelayResponse {
        switch (method, path) {
        case (.get, "/account/config"):
            return Self.json(["version": "fixture", "email_enabled": false])
        case (.post, "/account/login"):
            world.state.withLock { $0.signedIn = true }
            return RelayResponse(status: 200, headers: ["content-type": "application/json",
                                                        "set-cookie": "__Host-ar_account=demo; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=604800"],
                                 body: Data(#"{"ok":true}"#.utf8))
        case (.post, "/account/logout"):
            world.state.withLock { $0.signedIn = false }
            return Self.json(["ok": true])
        case (.get, "/account/state"):
            let (signedIn, devices) = world.state.withLock { ($0.signedIn, $0.devices) }
            guard signedIn else { return Self.json([:], status: 401) }
            return Self.json(["devices": .array(devices.map { ["id": .string($0.id), "label": .string($0.label), "connectable": .bool($0.connectable)] }),
                              "voice": ["used_s": 600, "cap_s": 36000, "resets": "2027-01-01"],
                              "email": "fixture@example.invalid"])
        case (.post, "/account/select"):
            let id = body["id"].string()
            if id == DemoData.offline { return Self.json(["error": "电脑已离线，请等待上线后再连接", "code": "device_offline"], status: 409) }
            guard world.state.withLock({ $0.devices.contains { $0.id == id } }) else { return Self.json([:], status: 404) }
            return Self.json(["ok": true, "url": .string("/d/\(id)/")])
        case (.post, "/account/rename"):
            world.state.withLock { state in
                if let index = state.devices.firstIndex(where: { $0.id == body["id"].string() }) { state.devices[index].label = body["label"].string() }
            }
            return Self.json(["ok": true])
        case (.post, "/account/revoke"):
            let removed = world.state.withLock { state -> Bool in
                let before = state.devices.count
                state.devices.removeAll { $0.id == body["id"].string() }
                return state.devices.count < before
            }
            return removed ? Self.json(["ok": true]) : Self.json([:], status: 404)
        default:
            return method == .post && path.hasPrefix("/account/push/") ? push(String(path.dropFirst("/account/push/".count)), body) : Self.notFound
        }
    }

    /// 遥应通知 on the demo service (relay_push.py): it keeps the phone's token and "sends" nothing.
    func push(_ action: String, _ body: JSONValue) -> RelayResponse {
        let token = body["token"].string().lowercased()
        let (signedIn, available) = world.state.withLock { ($0.signedIn, $0.pushAvailable) }
        guard signedIn else { return Self.json([:], status: 401) }
        if action != "state", !available { return Self.json(["error": "服务器还没开通遥应通知", "code": "push_unavailable"], status: 409) }
        switch action {
        case "state":
            let (registered, phones) = world.state.withLock { ($0.pushTokens.contains(token), $0.pushTokens.count) }
            return Self.json(["available": .bool(available), "registered": .bool(registered), "phones": .number(Double(phones))])
        case "register":
            guard token.count >= 32, token.allSatisfy(\.isHexDigit) else { return Self.json(["error": "推送令牌无效"], status: 400) }
            world.state.withLock { _ = $0.pushTokens.insert(token) }
            return Self.json(["ok": true])
        case "unregister":
            world.state.withLock { _ = $0.pushTokens.remove(token) }
            return Self.json(["ok": true])
        case "test":
            guard world.state.withLock({ $0.pushTokens.contains(token) }) else {
                return Self.json(["error": "这部手机还没登记遥应通知，请重新打开"], status: 400)
            }
            return Self.json(["ok": true, "text": "本地示例：刚推了一条"])
        case "activity", "start-token":
            // 灵动岛 (relay_push.py): the demo keeps no islands; it only says the request was taken.
            return Self.json(["ok": true])
        case "island-test":
            return Self.json(["ok": true, "text": "本地示例：中转推了一条，看看岛"])
        default:
            return Self.notFound
        }
    }

    // MARK: A demo computer

    func computer(_ device: String, _ route: String, _ query: [String: String], _ method: HTTPMethod = .get, _ body: JSONValue = [:]) -> RelayResponse {
        if let desk = world.desk, device == DemoData.computerA, method == .get, route != "/api/chat",
           let answer = desk.get(route, query) { return answer }
        // The fake testing helper's own addresses, only when the demo was opened with it (handoff 3.7).
        if route.hasPrefix("/api/agents/testing/"), world.testingAgent {
            return agentRoute(route, query, method, body)
        }
        if method == .post, let answer = action(route, body, device: device) { return answer }
        let app = query["app"] ?? "codex"
        let chat = query["id"] ?? ""
        switch route {
        case "/api/agents/antigravity/state" where world.store != nil:
            return Self.json(world.control(app: "antigravity", chat: chat))
        case "/api/settings/delegation":
            return Self.json(["delegation_infer": .bool(world.state.withLock { $0.inferByDevice[device] ?? false })])
        case "/api/console/layout": return Self.json(world.consoleLayout(rows: query["rows"] == "1"))
        case "/api/chats":
            return chats(device: device, app: app, query: query)
        case "/api/chat":
            if world.desk != nil, device != DemoData.computerA { return originalHistory(app: app, chat: chat, before: query["before"]) }
            return history(app: app, chat: chat, before: query["before"])
        case "/api/chat/message":
            return Self.json(["id": .string(query["message"] ?? ""), "role": "assistant", "text": .string(DemoData.example)])
        case "/api/chat/search":
            return Self.json(["items": [["id": "m2", "role": "assistant", "snippet": "…原生阅读示例…"]]])
        case "/api/codex/state", "/api/claude/state", "/api/deepseek/state":
            let source = String(route.dropFirst(5).prefix { $0 != "/" })
            world.state.withLock { $0.stateReads.append((source, chat, query["fresh"] == "1")) }
            return Self.json(world.control(app: source, chat: chat))
        case "/api/codex/receipt":
            return Self.json(world.receipt(query["request_id"] ?? "") ?? ["state": "unknown"])
        case "/api/deepseek/receipt":
            guard case .object(var fields)? = world.receipt(query["request_id"] ?? "") else { return Self.json(["state": "unknown"]) }
            fields["id"] = .string(chat)
            return Self.json(.object(fields))
        case "/api/deepseek/models":
            return Self.json(world.site?.models ?? DemoData.deepseekModels)
        case "/api/deepseek/permissions":
            return Self.json(DemoData.deepseekPermissions)
        case "/api/agents":
            // The manifest list (handoff 3.2): only the assistants this demo computer has.
            var manifest = DemoData.agents(world.apps(of: device)).object
            manifest["agents"] = .array(manifest["agents"]?.array.map { entry in
                guard ["codex", "deepseek"].contains(entry["id"].string()) else { return entry }
                var agent = entry.object
                var capabilities = entry["capabilities"].object
                capabilities["rename"] = true
                agent["capabilities"] = .object(capabilities)
                return .object(agent)
            } ?? [])
            return Self.json(.object(manifest))
        case "/api/chat/projects":
            if let store = world.store { return Self.json(store.tree) }
            return Self.json(DemoData.tree(device: device, apps: world.apps(of: device), more: query["more"], rows: namedRows(world.firstPage(), device: device),
                                           deepseekProject: world.site?.project ?? "固定测试项目"))
        case "/api/chats/children":
            let offset = max(0, Int(query["offset"] ?? "") ?? 0)
            let kids: [JSONValue]
            if chat == "demo", app == "codex", query["group_delegated"] == "1" {
                let root = groupedDemoRows(device: device, app: "all").first { $0["id"].string() == chat }
                let embedded = root?["children"].array ?? []
                kids = embedded + ((root?["child_count"].int() ?? 0) > embedded.count ? [readableDemoChild] : [])
            } else {
                let branches = world.firstPage().first { $0["app"].string() == app && $0["id"].string() == chat }?["branches"].array ?? []
                kids = (chat == "deepseek-demo" ? DemoData.deepseekChildren : []) + branches
            }
            return Self.json(["items": .array(Array(kids.dropFirst(offset).prefix(50))), "total": .number(Double(kids.count)), "offset": .number(Double(offset))])
        case "/api/status":
            if world.site == nil, world.store == nil {
                return Self.json(["ok": true, "ui_version": "fixture", "layout_revision": .number(Double(world.layoutRevision()))])
            }
            return Self.json(["ok": true, "ui_version": "fixture"])
        case "/api/chat/folders":
            if let store = world.store { return Self.json(["items": [["path": "notes", "name": .string(store.project)]]]) }
            return Self.json(world.folders(app: app))
        case "/api/chat/new/options":
            if world.store != nil { return Self.json(["models": []]) }
            return Self.json(DemoData.parse(#"{"models":[{"id":"fixture-model","label":"测试模型","efforts":[{"id":"medium","label":"中"}]}]}"#))
        case "/api/chat/new/state":
            return Self.json(world.newState(query["request_id"] ?? ""))
        case "/api/composer/references", "/api/chat/new/references":
            let kind = query["kind"] ?? "chat"
            return Self.json(["items": [["kind": .string(kind), "id": "fixture-reference", "app": .string(app), "name": "固定引用", "title": "固定引用"]]])
        case "/api/composer/commands":  // 0.6.6: what the box offers after / (composer_commands.py)
            return Self.json(["items": [["name": "compact", "text": "/compact", "title": "压缩上下文",
                                         "detail": "把较早的对话压成摘要，腾出上下文", "input": "", "scope": "内置命令"]]])
        case "/api/chat/archived":
            return Self.json(world.archivedList())
        case "/api/usage":  // 11-17: Codex live with one reset credit, Claude's one limit from its window
            return Self.json(world.usage())
        case "/api/notify":
            return Self.json(world.notifyState())
        case "/api/voice/status":
            return Self.json(["local": ["ready": true], "cloud": ["ready": true]])
        case "/api/voice/terms":
            return Self.json(world.state.withLock { $0.dictionaries[device, default: DemoVoiceDictionary()].snapshot })
        case "/api/chat/files":
            if let store = world.store {
                return Self.json(["items": .array(chat == "retry" && (query["message"] ?? "").isEmpty ? [store.file] : [])])
            }
            // DeepSeek's presented file is listed too; asked for one message, only that message's files.
            if query["message"] == "fp-2" { return Self.json(["items": .array(DemoData.previewFiles.map { $0.pageJSON })]) }
            let all = world.site?.files ?? (DemoData.files + (app == "deepseek" ? [DemoData.deliverable] : []))
            let message = query["message"] ?? ""
            return Self.json(["items": .array(message.isEmpty ? all : all.filter { $0["message_id"].string() == message })])
        case "/api/file/meta":
            if query["file"] == "fixture-chunked" { return Self.json(DemoData.chunkedFile) }
            if let store = world.store, query["file"] == "store-md" { return Self.json(store.file) }
            // 文件预览示例's files: the answer's own entry says what the page shows.
            if let file = DemoData.previewFile(query["file"] ?? "") {
                var meta: [String: JSONValue] = ["kind": .string(file.kind),
                                                 "name": .string(file.name),
                                                 "state": .string(file.state.isEmpty ? "current" : file.state),
                                                 "size": .number(Double(file.size))]
                if !file.preview.isEmpty { meta["preview"] = .string(file.preview) }
                return Self.json(.object(meta))
            }
            // A computer file's ticket: always a download, as remote.py answers for pc.… tickets.
            if query["file"] == "fixture-download" {
                return Self.json(["kind": "download", "name": "遥应下载测试.txt", "state": "current", "size": .number(Double(Data(DemoData.computerFile.utf8).count))])
            }
            // An Office file over the 30 MB a page shows by itself, not listed; a smaller one is fetched and drawn.
            if query["file"] == "fixture-office-big" {
                return Self.json(["kind": "download", "name": "季度汇报.pptx", "state": "current", "size": 33_554_432, "preview": "pdf"])
            }
            if query["file"] == "fixture-office-mid" {
                return Self.json(["kind": "download", "name": "季度汇报.pptx", "state": "current", "size": 26_214_400, "preview": "pdf"])
            }
            let file = (world.site?.files ?? (DemoData.files + [DemoData.deliverable])).first { $0["id"].string() == query["file"] }
            var meta: [String: JSONValue] = ["kind": file?["kind"] ?? "text", "name": file?["name"] ?? "安全预览.html", "state": "current", "size": file?["size"] ?? 60]
            if let preview = file?["preview"], !preview.isNull { meta["preview"] = preview }
            return Self.json(.object(meta))
        case "/api/file/zip":
            return Self.json(DemoData.previewZip)
        case "/api/file/resource":
            // The two resources 文件预览示例's Markdown and HTML pages name beside themselves.
            switch query["path"] ?? "" {
            case "pic.png":
                return RelayResponse(status: 200, headers: ["content-type": "image/png"],
                                     body: Data(base64Encoded: DemoData.png) ?? Data())
            case "style.css":
                return RelayResponse(status: 200, headers: ["content-type": "text/css"],
                                     body: Data(DemoData.previewCSS.utf8))
            default:
                return Self.notFound
            }
        case "/api/file/text":
            if query["file"] == "fixture-chunked" {
                guard let page = DemoData.chunkedPage(offset: query["offset"] ?? "0") else {
                    return Self.json(["error": "这个位置读不了，请从头重新打开文件"], status: 400)
                }
                return Self.json(page)
            }
            if let store = world.store, query["file"] == "store-md" { return Self.json(["text": .string(store.fileText)]) }
            // A text file the computer cannot read as text (its preview fails; the file can still be saved).
            if query["file"] == "fixture-broken" { return Self.json(["error": "无法按 UTF-8 或 UTF-16 预览，请下载原文件"], status: 400) }
            return Self.json(["text": .string(DemoData.textFile(query["file"] ?? ""))])
        case "/api/chat/diff":
            return Self.json(DemoData.parse(#"{"ref":"fixture-diff","path":"测试.txt","hunks":["@@ -1 +1 @@\n-旧内容\n+新内容"],"next":null}"#))
        case "/api/files/places":
            return Self.json(DemoData.parse(#"{"items":[{"name":"固定目录","path":"D:/fixture","kind":"conversation"}]}"#))
        case "/api/files/list":
            return Self.json(DemoData.parse(#"{"path":"D:/fixture","parent":"","folder":{"kind":"folder","app":"pc","id":"fixture-folder-ref","name":"fixture","path":"D:/fixture"},"items":[{"kind":"file","app":"pc","id":"fixture-file-ref","download_id":"fixture-download","name":"遥应下载测试.txt","path":"D:/fixture/遥应下载测试.txt","size":18}]}"#))
        default:
            return Self.notFound
        }
    }

    /// The POST routes of a demo computer: sending, receipts' counterpart, Claude's desktop and the settings.
    func action(_ route: String, _ body: JSONValue, device: String) -> RelayResponse? {
        if let desk = world.desk, device == DemoData.computerA, let response = desk.post(route, body) { return response }
        let reply: (status: Int, reply: JSONValue)
        switch route {
        case "/api/console/sidechat/create": reply = world.createSideChat(device: device, body: body)
        case "/api/settings/delegation":
            guard case .bool(let flag) = body["delegation_infer"] else { return Self.json([:], status: 400) }
            world.state.withLock { $0.inferByDevice[device] = flag }
            reply = (200, ["delegation_infer": .bool(flag)])
        case "/api/console/layout": reply = world.consoleLayoutAction(body)
        case "/api/chats/unlink":
            guard body["app"].string() == "deepseek", body["id"].string() == "deepseek-demo" else {
                return Self.notFound
            }
            world.state.withLock { _ = $0.unlinkedDevices.insert(device) }
            reply = (200, ["ok": true, "text": "已移出到顶层列表"])
        case "/api/codex/send", "/api/codex/stop", "/api/codex/queue-action", "/api/codex/answer":
            reply = world.command(app: "codex", route: String(route.dropFirst("/api/codex/".count)), body: body)
        case "/api/chat/send":
            reply = world.command(app: body["app"].string(), route: "send", body: body)
        case "/api/deepseek/send":
            var fields = body.object
            if body["intent"].string() == "steer" { fields["intent"] = "auto" }
            reply = world.command(app: "deepseek", route: "send", body: .object(fields))
        case "/api/deepseek/stop":
            var fields = body.object
            fields["operation_id"] = .string(body["operation_id"].string())
            reply = world.command(app: "deepseek", route: "stop", body: .object(fields))
        case "/api/deepseek/queue":
            let fields: JSONValue = ["request_id": .string(body["request_id"].string()), "message_id": .string(body["item_id"].string()),
                                     "action": .string(body["action"].string() == "steer" ? "promote" : "cancel")]
            reply = world.command(app: "deepseek", route: "queue-action", body: fields)
        case "/api/chat/check":
            reply = (200, world.claudeCheck(offset: body["offset"].int64()))
        // 11-27 (design §4.3; handoff 11-27 §6.4): 结束这条命令，马上插话, at the assistant's own address (the computer also
        // keeps the old /api/codex/kill-command).
        case "/api/agents/codex/kill-command", "/api/codex/kill-command":
            reply = world.killCommand(body)
        case "/api/usage/codex-reset":  // one reset credit, after the phone said yes
            reply = world.usageReset(body)
        case "/api/claude/choose":
            reply = (200, world.claudeChoose(token: body["token"].string()))
        case "/api/claude/catalog":
            reply = (200, world.claudeCatalog(chat: body["id"].string(), fresh: body["fresh"].bool()))
        case "/api/claude/setting":
            reply = (200, world.claudeSetting(chat: body["id"].string(), kind: body["kind"].string(), name: body["name"].string()))
        case "/api/claude/close-menu":
            reply = (200, ["ok": true])
        case "/api/deepseek/model":
            world.deepseekModel(body["settings"])
            reply = (200, ["ok": true, "text": "本地示例：设置已记录"])
        case "/api/deepseek/permission":
            world.deepseekPermission(body["preset"].string())
            reply = (200, ["ok": true, "text": "本地示例：设置已记录"])
        case "/api/chat/open":
            reply = (200, ["ok": true, "text": "本地示例：没有真的打开电脑上的窗口"])
        case "/api/claude/next":
            reply = world.claudeNext(label: body["label"].string())
        case "/api/claude/task":
            reply = world.claudeTask(title: body["title"].string(), button: body["button"].string())
        case "/api/deepseek/approval":
            reply = (200, world.deepseekApproval(event: body["event_id"].string(), choice: body["choice"].string()))
        case "/api/deepseek/answer":
            reply = (200, ["ok": true])
        case "/api/chat/new/draft":
            reply = (200, world.newDraft())
        case "/api/chat/new":
            reply = (200, world.createNew(body))
        case "/api/chat/new/retry":
            reply = (200, world.retryNew(body["request_id"].string()))
        case "/api/notify":
            reply = (200, world.setBark(body["address"].string()))
        case "/api/notify/test":
            reply = (200, world.notifyTest())
        case "/api/voice/terms", "/api/voice/terms/entry", "/api/voice/terms/remove", "/api/voice/terms/learn":
            reply = world.state.withLock { $0.dictionaries[device, default: DemoVoiceDictionary()].change(route, body) }
        case "/api/voice/tidy":
            reply = (200, ["text": .string(DemoData.tidied), "fixes": []])
        case "/api/voice", "/api/voice/stream/start", "/api/voice/stream/chunk", "/api/voice/stream/end", "/api/voice/stream/cancel", "/api/voice/stream/cloud":
            reply = (200, world.voice(String(route.dropFirst("/api/".count))))
        case "/api/chat/rename":
            let app = body["app"].string()
            let id = body["id"].string()
            let title = body["title"].string()
            guard ["codex", "deepseek"].contains(app), world.apps(of: device).contains(app),
                  (world.firstPage() + [DemoData.older]).contains(where: { $0["app"] == body["app"] && $0["id"] == body["id"] })
            else { return Self.notFound }
            let key = ChatKey(scope: "", device: device, app: app, chat: id)
            titles.values.withLock { $0[key] = title }
            reply = (200, ["ok": true, "app": body["app"], "id": body["id"], "title": body["title"], "via": "demo"])
        case "/api/chat/archive":
            reply = world.archive(app: body["app"].string(), id: body["id"].string())
        case "/api/chat/unarchive":
            reply = (200, world.unarchive(app: body["app"].string(), id: body["id"].string()))
        case "/api/chat/delete":
            reply = world.delete(body)
        default:
            return nil
        }
        return Self.json(reply.reply, status: reply.status)
    }

    private var readableDemoChild: JSONValue {
        DemoData.row("demo-review", "检查演示记录", "测试项目", "", "idle", "codex", DemoData.now,
                     ["kind": "subagent", "parent": "demo", "readable": true])
    }

    private func namedRows(_ rows: [JSONValue], device: String) -> [JSONValue] {
        titles.values.withLock { titles in
            rows.map { row in
                let key = ChatKey(scope: "", device: device, app: row["app"].string(), chat: row["id"].string())
                guard let title = titles[key] else { return row }
                var fields = row.object
                fields["title"] = .string(title)
                return .object(fields)
            }
        }
    }

    private func groupedDemoRows(device: String, app: String) -> [JSONValue] {
        let rows = namedRows(world.firstPage(), device: device)
        let linked = !world.state.withLock { $0.unlinkedDevices.contains(device) }
        guard world.apps(of: device).contains("deepseek"),
              let parent = rows.first(where: { $0["id"].string() == "demo" }),
              let child = rows.first(where: { $0["id"].string() == "deepseek-demo" }) else { return rows }
        var delegated = child.object
        delegated["kind"] = "delegated"
        delegated["parent"] = parent["id"]
        delegated["parent_app"] = parent["app"]
        return rows.compactMap { row in
            if row == child, linked {
                if app == "deepseek" {
                    var floated = child.object
                    floated["delegated_from"] = ["app": parent["app"], "id": parent["id"], "title": parent["title"]]
                    return .object(floated)
                }
                return nil
            }
            if row == parent {
                var root = parent.object
                if linked && app == "all" {
                    root["children"] = [.object(delegated)]
                    root["child_count"] = 2
                } else {
                    root["children"] = [readableDemoChild]
                    root["child_count"] = 1
                }
                return .object(root)
            }
            return row
        }
    }

    func chats(device: String, app: String, query: [String: String]) -> RelayResponse {
        let words = query["query"] ?? ""
        switch words {
        case "performance":
            return Self.json(["items": [DemoData.row("performance", "长会话性能示例", "固定数据", "200条消息", "idle", "codex", 0)], "has_more": false])
        case "error":
            return Self.json(["error": "本地示例：服务暂时不可用"], status: 503)
        case "expired":
            return Self.json([:], status: 401)
        default:
            break
        }
        let cursor = query["cursor"]
        let has = world.apps(of: device)
        let status = query["status"] ?? "all"
        let first = query["group_delegated"] == "1" ? groupedDemoRows(device: device, app: app) : namedRows(world.firstPage(), device: device)
        let rows = (cursor == nil ? first : namedRows([DemoData.older], device: device)).filter { row in
            has.contains(row["app"].string()) && (app == "all" || listSourceIDs(app).contains(row["app"].string()))
                && (words.isEmpty || row["title"].string().contains(words) || row["folder"].string().contains(words))
                && Self.statusMatches(row["status"].string(), status)
        }
        // The second page is the one finished row: a list of another state has none.
        let more = world.store == nil && world.site == nil && cursor == nil && words.isEmpty && Self.statusMatches(DemoData.older["status"].string(), status)
        return Self.json(["items": .array(rows), "next_cursor": more ? "page2" : .null, "has_more": .bool(more)])
    }

    static func statusMatches(_ value: String, _ filter: String) -> Bool {
        switch filter {
        case "running": return value == "running"
        case "waiting": return value == "waiting"
        case "idle", "done": return ["idle", "stopped", "failed"].contains(value)
        default: return true
        }
    }

    func history(app: String, chat: String, before: String?) -> RelayResponse {
        if let desk = world.desk {
            var query = ["app": app, "id": chat]
            query["before"] = before
            if let answer = desk.get("/api/chat", query) { return answer }
        }
        return originalHistory(app: app, chat: chat, before: before)
    }

    private func originalHistory(app: String, chat: String, before: String?) -> RelayResponse {
        let rows = world.firstPage()
        let row = rows.first { $0["id"].string() == chat && $0["app"].string() == app }
        let title = row?["title"].string() ?? "固定对话"
        var page: [String: JSONValue] = ["app": .string(app), "id": .string(chat), "title": .string(title),
                                         "folder": .string(world.site?.project ?? (app == "deepseek" ? "固定测试项目" : "测试项目")), "runtime": DemoData.runtime(app)]
        if let row {
            for key in ["parent", "kind", "branches", "branch_count"] where row.has(key) { page[key] = row[key] }
            if row.has("parent") {
                page["parent_title"] = rows.first { $0["id"] == row["parent"] && $0["app"] == row["app"] }?["title"]
            }
        }
        if let store = world.store {
            page["folder"] = .string(store.project)
            page["runtime"] = [:]
            page["messages"] = .array(store.messages(chat: chat))
        } else if let site = world.site, world.createdText(chat) == nil {
            page["messages"] = .array(site.messages(chat: chat))
        } else if chat == "performance" {
            page["messages"] = .array(DemoData.performance)
        } else if page["kind"] == "fork", world.createdText(chat)?.isEmpty == true {
            page["messages"] = []
        } else if let text = world.createdText(chat) {
            page["messages"] = [DemoData.message(chat + "-1", "user", text.isEmpty ? "请查看这些图片或引用。" : text),
                                DemoData.message(chat + "-2", "assistant", "本地示例：收到，这是固定的回复。")]
        } else if before != nil {
            page["messages"] = [DemoData.message("m0", "user", "更早的测试消息。")]
        } else {
            page["messages"] = .array(DemoData.messages(app: app, chat: chat, nextPressed: world.nextPressed, steer: world.steerDemo))
            page["next_cursor"] = "m1"
            page["has_more"] = .bool(app == "codex")
        }
        return Self.json(.object(page))
    }
}

/// Only the desk computer has messages to push. Other fixtures keep their quiet stream open so the conversation
/// keeps the state its first read brought instead of looking disconnected a moment later.
extension DemoTransport: RelayStreamingTransport {
    public func stream(_ request: RelayRequest) async throws -> RelayStream {
        if let desk = world.desk, request.url.path == "/d/" + DemoData.computerA + "/api/desk/feed" {
            let rows = Int(Self.query(request.url)["rows"] ?? "") ?? 60
            return RelayStream(status: 200, chunks: desk.feed(rows: rows))
        }
        if let desk = world.desk, request.url.path == "/d/" + DemoData.computerA + "/api/events" {
            let query = Self.query(request.url)
            return RelayStream(status: 200, chunks: desk.live(app: query["app"] ?? "", chat: query["id"] ?? ""))
        }
        return RelayStream(status: 200, chunks: AsyncThrowingStream { _ in })
    }
}
