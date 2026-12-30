import Foundation
import Synchronization
import TeleplyModel

/// The made-up world of the phone's own first page (docs/ios-desk/design.md §9): what a 0.29 computer would send about it, and
/// what happens when it is asked something. Nothing in it is anybody's.
public final class DemoDesk: Sendable {
    public let english: Bool
    static let apps = ["codex", "claude", "deepseek", "antigravity"]
    private let state: Mutex<ComputerState>
    private let clock: @Sendable () -> Int64
    private let wait: @Sendable (Duration) async throws -> Void
    private let offset: Int64

    /// [pace]: how many times as long as usual takes what is being done at the start.
    public init(english: Bool = false, pace: Int64 = 1, clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
                wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.english = english
        self.clock = clock
        self.wait = wait
        self.offset = DemoDeskStory.date(27, 21, 12) - clock()
        self.state = Mutex(ComputerState(story: DemoDeskStory(english: english), pace: pace))
    }

    private func read<T: Sendable>(_ work: (inout ComputerState) -> T) -> T {
        state.withLock { computer in
            computer.advance(clock() + offset)
            return work(&computer)
        }
    }

    func get(_ route: String, _ query: [String: String]) -> RelayResponse? {
        read { $0.get(route, query) }
    }

    func post(_ route: String, _ body: JSONValue) -> RelayResponse? {
        read { $0.post(route, body) }
    }

    func file(_ id: String) -> Data? {
        read { $0.files[id]?.bytes }
    }

    /// Pulling a chunk is the only thing that waits. Dropping a stream leaves no producer behind, and reconnecting
    /// with a different row limit never changes what a second reader has already seen.
    func feed(rows: Int) -> AsyncThrowingStream<[UInt8], any Error> {
        let reader = Reader()
        return AsyncThrowingStream(unfolding: { [self] in
            while true {
                try Task.checkCancellation()
                if let frame = read({ $0.frame(rows, reader) }) {
                    let data = try frame.data.encoded()
                    return Array("event: \(frame.name)\ndata: ".utf8) + Array(data) + [10, 10]
                }
                try await wait(.seconds(1))
            }
        })
    }
}

private struct ResultFile: Sendable {
    let id: String
    let name: String
    let kind: String
    let bytes: Data

    var ref: FileRef {
        let image = kind == "picture", web = kind == "web"
        let fileKind = kind == "pdf" ? "pdf" : image ? "image" : web ? "text" : "download"
        let view = kind == "pdf" ? "pdf" : image ? "image" : web ? "html" : kind == "excel" ? "table" : "download"
        return FileRef(id: id, name: name, path: "Demo/" + name, kind: fileKind, view: view,
                       size: Int64(bytes.count), state: "current", version: id, width: image ? 320 : 0, height: image ? 320 : 0,
                       thumb: image, via: ["presented"])
    }

    var made: JSONValue {
        ["name": .string(name), "path": .string(ref.path), "kind": .string(kind), "size": .number(Double(bytes.count)), "open": true]
    }
}

private extension DemoDeskStory {
    var files: [String: ResultFile] {
        let docx = english ? DemoDeskPictures.documentEN : DemoData.docx
        let xlsx = english ? DemoDeskPictures.workbookEN : (Data(base64Encoded: DemoData.xlsx, options: .ignoreUnknownCharacters) ?? Data())
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{margin:8%;font:18px system-ui;color:#272543}h1{padding:1em;background:#6957d8;color:white;border-radius:16px}</style>
        <h1>\(word("我的作品", "My work"))</h1><p>\(word("海报设计 · 街景摄影 · 插画", "Posters · Street photography · Illustration"))</p>
        <h2>\(word("经历", "Experience"))</h2><p>\(word("为校园展览做视觉设计。", "Visual design for student exhibitions."))</p>
        <h2>\(word("联系方式", "Contact"))</h2><p>hello@example.invalid</p>
        """
        var files: [String: ResultFile] = [:]
        func add(_ id: String, _ name: String, _ kind: String, _ data: Data) {
            files[id] = ResultFile(id: id, name: name, kind: kind, bytes: data)
        }
        let references = word("第三章 参考文献.docx", "Chapter 3 References.docx")
        add("paper", references, "word", english ? DemoDeskPictures.referencesEN : DemoDeskPictures.referencesZH)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-TeleplyTestPDF") {
            add("paper", word("第三章 参考文献.pdf", "Chapter 3 References.pdf"), "pdf",
                Data(base64Encoded: DemoData.pdf, options: .ignoreUnknownCharacters) ?? Data())
        }
        #endif
        add("revised", references, "word", english ? DemoDeskPictures.revisedEN : DemoDeskPictures.revisedZH)
        add("trip", word("日本七天.docx", "Seven days in Japan.docx"), "word", docx)
        add("cv", word("简历.docx", "Resume.docx"), "word", docx)
        add("toast", word("婚礼致辞.docx", "Wedding toast.docx"), "word", docx)
        add("cust", word("客户表 按城市.xlsx", "Customers by city.xlsx"), "excel", xlsx)
        add("bill", word("报销单.xlsx", "Expenses.xlsx"), "excel", xlsx)
        add("ppt", word("季度汇报.pptx", "Quarterly review.pptx"), "ppt", english ? DemoDeskPictures.deckEN : DemoDeskPictures.deckZH)
        add("web", word("个人主页.html", "Portfolio.html"), "web", Data(html.utf8))
        add("menu", word("菜单.png", "Menu.png"), "picture", DemoDeskPictures.menu)
        add("sign", word("店铺招牌.png", "Shop sign.png"), "picture", DemoDeskPictures.sign)
        add("photo", word("山景.png", "Mountains.png"), "picture", DemoDeskPictures.photo)
        return files
    }
}

struct DemoDeskChat: Sendable {
    let id: String
    let app: String
    var name: String
    var matter: String
    var folder: String
    var at: Int64
    var row = ""
    var parent = ""
    var program = false
    var archived = false
    var seen = true
    var version = 1
    var state = "done"
    var latest = ""
    var file = ""
    var question: JSONValue?
    var picks: [String: JSONValue] = [:]
    var job: DemoDeskTurn?
    var finished = 0
    var due: Int64 = 0
    var interval: Int64 = 3_000
    var messages: [JSONValue] = []
    var turn = ""
    var queue: [JSONValue] = []

    var key: String { app + ":" + id }
    var title: String { matter.isEmpty ? name : name + " · " + matter }
    var cwd: String { folder.isEmpty ? "" : "Demo/" + folder }
    var active: Bool { state == "running" || state == "waiting" }
    var by: String { program ? "program" : "person" }
    var kind: String { parent.isEmpty ? "" : "side_chat" }
    var step: String {
        guard state == "running", let job, job.steps.indices.contains(finished) else { return "" }
        return job.steps[finished]
    }
    var started: Int64
    var lastAnswer: String { messages.last(where: { $0["role"] == "assistant" })?["text"].string() ?? "" }

    init(id: String, app: String, name: String, matter: String, folder: String, at: Int64) {
        self.id = id
        self.app = app
        self.name = name
        self.matter = matter
        self.folder = folder
        self.at = at
        self.started = at - 180_000
        self.turn = "sample:" + id
    }

    mutating func append(_ role: String, _ text: String, _ when: Int64, file: String = "", mid: Bool = false, rid: String = "") {
        let stamp = Date(timeIntervalSince1970: Double(when) / 1_000).ISO8601Format()
        var fields: [String: JSONValue] = ["time": .string(stamp), "order": .number(Double(messages.count + 1))]
        if mid { fields["phase"] = "commentary" }
        if !rid.isEmpty { fields["client_request_id"] = .string(rid) }
        if !file.isEmpty { fields["sample_file"] = .string(file) }
        messages.append(DemoData.message(id + "-\(messages.count + 1)", role, text, fields))
    }

    mutating func begin(_ task: DemoDeskTurn, at now: Int64, rid: String, continuing: Bool = false) {
        if !continuing {
            turn = rid.isEmpty ? "turn:\(id):\(version)" : "sent:" + rid
            started = now
        }
        if !task.matter.isEmpty { matter = task.matter }
        at = now
        state = "running"
        question = nil
        latest = ""
        file = ""
        seen = true
        job = task
        finished = 0
        interval = 3_000
        due = now + interval
        version += 1
    }

    mutating func advance(_ now: Int64, story: DemoDeskStory) {
        while state == "running", let task = job, due <= now {
            at = due
            finished += 1
            version += 1
            if id == "disk", finished == 1 {
                state = "waiting"
                question = story.card(self, since: at)
            } else if finished >= task.steps.count {
                state = "done"
                seen = false
                latest = task.line
                file = task.file
                append("assistant", task.answer, at, file: file)
                job = nil
                if !queue.isEmpty {
                    let first = queue.removeFirst()
                    let rid = first["rid"].string()
                    append("user", first["text"].string(), at, rid: rid)
                    begin(story.next(id), at: at, rid: rid)
                }
            } else {
                due += interval
            }
        }
    }

    var plan: JSONValue {
        guard let job else { return .null }
        let items: [JSONValue] = job.steps.enumerated().map { i, text in
            ["text": .string(text), "state": .string(i < finished ? "done" : i == finished && state == "running" ? "now" : "todo")]
        }
        return ["items": .array(items), "done": .number(Double(finished)), "total": .number(Double(items.count))]
    }

    fileprivate func record(_ files: [String: ResultFile]) -> JSONValue {
        let made = files[file].map { [$0.made] } ?? []
        return ["key": .string(key), "app": .string(app), "id": .string(id), "v": .number(Double(version)),
                "root": .string(parent.isEmpty ? key : parent), "by": .string(by), "title": .string(title),
                "object": .string(name), "matter": .string(matter), "cwd": .string(cwd), "folder": .string(folder),
                "turn": .string(turn), "state": .string(state), "started": .number(Double(started)), "ended": .number(Double(active ? 0 : at)),
                "step": .string(step), "plan": plan, "latest": .string(latest), "cards": .array(question.map { [$0] } ?? []),
                "made": .array(made), "place": .null, "can_stop": .bool(active), "stopping": false,
                "set": .object(picks), "want": [:], "queue": .array(queue), "seen": .bool(seen)]
    }

    var item: JSONValue {
        ["key": .string(key), "app": .string(app), "title": .string(title), "matter": .string(matter), "at": .number(Double(at)),
         "line": .string(latest), "parent": .string(parent), "by": .string(by), "kind": .string(kind)]
    }

    var summary: JSONValue {
        var extra: [String: JSONValue] = ["cwd": .string(cwd), "kind": .string(kind)]
        if let colon = parent.firstIndex(of: ":") {
            extra["parent_app"] = .string(String(parent[..<colon]))
            extra["parent"] = .string(String(parent[parent.index(after: colon)...]))
        }
        return DemoData.row(id, title, folder, latest, active ? state : "idle", app, at, extra)
    }
}

private struct ComputerState: Sendable {
    let story: DemoDeskStory
    let files: [String: ResultFile]
    var chats: [String: DemoDeskChat]
    var now: Int64 = 0
    var seq = 0
    var hidden: Set<String> = []
    var pins = ["one:deepseek:rent"]
    /// Every main conversation has a row of its own.
    var threads = false
    var programsAsked = false
    var created: [String: JSONValue] = [:]
    var receipts: [String: JSONValue] = [:]
    var answered: [String: JSONValue] = [:]

    init(story: DemoDeskStory, pace: Int64) {
        self.story = story
        files = story.files
        chats = Dictionary(uniqueKeysWithValues: story.chats.map { ($0.key, $0) })
        #if DEBUG
        // Conversations under others, a row for each main one, as today's computers send them: for the walks (WalkCase).
        if ProcessInfo.processInfo.arguments.contains("-TeleplyDemoFamily") {
            for (row, head) in [("obj:paper", "claude:paper"), ("obj:move", "codex:list")] {
                for (key, chat) in chats where chat.row == row && key != head { chats[key]?.parent = head }
            }
            for (key, chat) in chats { chats[key]?.row = "thread:" + (chat.parent.isEmpty ? key : chat.parent) }
            pins = ["thread:deepseek:rent"]
            threads = true
        }
        #endif
        for (key, chat) in chats where chat.state == "running" {
            chats[key]?.due += chat.interval * (pace - 1)
            chats[key]?.interval *= pace
        }
    }

    mutating func advance(_ time: Int64) {
        now = max(now, time)
        for key in Array(chats.keys) where chats[key]?.state == "running" {
            guard var chat = chats[key], chat.due <= now else { continue }
            let queued = chat.queue
            chat.advance(now, story: story)
            if queued.count > chat.queue.count {
                for entry in queued.prefix(queued.count - chat.queue.count) { receipt(chat, entry["rid"].string(), "accepted") }
            }
            chats[key] = chat
            hidden.remove(chat.row)
        }
    }

    var listed: [DemoDeskChat] {
        chats.values.filter { !$0.program && !$0.archived && !hidden.contains($0.row) }.sorted { ($0.at, $0.key) > ($1.at, $1.key) }
    }

    func row(_ id: String, _ members: [DemoDeskChat], all: Bool = false) -> JSONValue {
        let ordered = members.sorted { ($0.at, $0.key) > ($1.at, $1.key) }
        let name = ordered.first { $0.parent.isEmpty }?.name ?? ""
        let waiting = ordered.contains { $0.state == "waiting" }
        let pinned = pins.contains(id)
        let cap = ordered.contains { !$0.parent.isEmpty } ? 20 : 8
        let apps = Set(ordered.map(\.app)).sorted()
        let kind = id.hasPrefix("thread:") ? "thread" : id.hasPrefix("obj:") ? "object" : "one"
        return ["id": .string(id), "kind": .string(kind), "name": .string(name),
                "pinned": .bool(pinned), "rank": .number(waiting ? 0 : pinned ? 1 : 2), "at": .number(Double(ordered.first?.at ?? 0)),
                "count": .number(Double(ordered.count)), "apps": .array(apps.map(JSONValue.string)),
                "items": .array(ordered.prefix(all ? ordered.count : cap).map(\.item))]
    }

    func rows(_ entries: [DemoDeskChat]) -> [JSONValue] {
        let groups = Dictionary(grouping: entries, by: \.row)
        func order(_ id: String) -> (Int, Int64, String) {
            let group = groups[id] ?? []
            if let since = group.compactMap({ $0.question?["since"].int64() }).min() { return (0, since, id) }
            if let index = pins.firstIndex(of: id) { return (1, Int64(index), id) }
            return (2, -(group.map { $0.active ? $0.started : $0.at }.max() ?? 0), id)
        }
        return groups.keys.sorted { order($0) < order($1) }.map { row($0, groups[$0] ?? []) }
    }
}

private struct Picture: Sendable, Equatable {
    let records: [String: JSONValue]
    let rows: [String: JSONValue]
    let order: [String]
    let more: Bool
    var keys: [String] { records.keys.sorted() }
}

private final class Reader: Sendable {
    struct Cursor: Sendable {
        var picture: Picture?
        var sent: Int64 = 0
    }
    let cursor = Mutex(Cursor())
}

private extension ComputerState {
    mutating func frame(_ limit: Int, _ reader: Reader) -> DeskFrame? {
        let entries = listed
        let allRows = rows(entries)
        let slice = allRows.prefix(max(0, limit))
        let current = Picture(records: Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.record(files)) }),
                              rows: Dictionary(uniqueKeysWithValues: slice.map { ($0["id"].string(), $0) }),
                              order: slice.map { $0["id"].string() }, more: slice.count < allRows.count)
        return reader.cursor.withLock { cursor -> DeskFrame? in
            let previous = cursor.picture
            if previous == current, now - cursor.sent < 4_000 { return nil }
            cursor.picture = current
            cursor.sent = now
            seq += 1
            let sequence = JSONValue.number(Double(seq)), stamp = JSONValue.number(Double(now))
            let order = JSONValue.array(current.order.map(JSONValue.string))
            guard let previous else {
                let snapshot: JSONValue = ["run": "d", "seq": sequence, "now": stamp, "live": .array(current.keys.compactMap { current.records[$0] }),
                                           "rows": .array(Array(slice)), "order": order, "more": .bool(current.more), "old": 0]
                return DeskFrame(name: "snapshot", data: snapshot)
            }
            if previous == current { return DeskFrame(name: "beat", data: ["seq": sequence, "now": stamp]) }
            let put = current.keys.filter { current.records[$0] != previous.records[$0] }
            let changed = current.order.filter { current.rows[$0] != previous.rows[$0] }
            let gone = previous.keys.filter { current.records[$0] == nil }
            let removed = previous.order.filter { current.rows[$0] == nil }
            var change: [String: JSONValue] = ["seq": sequence, "now": stamp, "order": order]
            if !put.isEmpty { change["put"] = .array(put.compactMap { current.records[$0] }) }
            if !gone.isEmpty { change["gone"] = .array(gone.map(JSONValue.string)) }
            if !changed.isEmpty { change["rows"] = .array(changed.compactMap { current.rows[$0] }) }
            if !removed.isEmpty { change["rows_gone"] = .array(removed.map(JSONValue.string)) }
            if previous.more != current.more { change["more"] = .bool(current.more) }
            return DeskFrame(name: "change", data: .object(change))
        }
    }
}


private extension ComputerState {
    mutating func get(_ route: String, _ query: [String: String]) -> RelayResponse? {
        let id = query["id"] ?? "", app = query["app"] ?? "codex", rid = query["request_id"] ?? ""
        let chat = chats[query["key"] ?? app + ":" + id]
        let result: JSONValue
        switch route {
        case "/api/agents":
            var manifest = DemoData.agents(DemoDesk.apps).object
            let agents = manifest["agents"]?.array ?? []
            manifest["agents"] = .array(agents.map { agent in
                var fields = agent.object
                var capabilities = agent["capabilities"].object
                capabilities["send_modes"] = ["send", "steer"]
                capabilities["steer"] = true
                if agent["id"] == "antigravity" {
                    // What a new conversation can take with it, as the real one says it (agents/antigravity.py).
                    capabilities["settings"] = ["model", "permission"]
                    for name in ["new_projectless", "new_permission_options", "new_attachments"] { capabilities[name] = true }
                }
                fields["capabilities"] = .object(capabilities)
                if story.english {
                    var ui = agent["ui"].object
                    ui["waiting_text"] = "Waiting for you"
                    fields["ui"] = .object(ui)
                }
                return .object(fields)
            })
            result = .object(manifest)
        case "/api/desk/thing":
            let members = chats.values.filter { $0.row == id }
            guard !members.isEmpty else { return missing }
            result = row(id, members, all: true)
        case "/api/desk/find": result = find(query)
        case "/api/desk/said":
            guard let chat else { return missing }
            result = ["text": .string(chat.lastAnswer)]
        case "/api/desk/choices":
            guard let chat else { return missing }
            result = story.choices(chat.app)
        case "/api/desk/made", "/api/file/thumb":
            let file = route == "/api/desk/made" ? chat?.file : query["file"]
            guard let file, let picture = files[file], picture.kind == "picture", (query["n"] ?? "0") == "0" else { return missing }
            return RelayResponse(status: 200, headers: ["content-type": "image/png"], body: picture.bytes)
        case "/api/chat":
            guard let chat else { return missing }
            var page = chat.summary.object
            page["messages"] = .array(query["before"] == nil ? chat.messages.map(message) : [])
            page["has_more"] = false
            page["runtime"] = [:]
            if let parent = chats[chat.parent] { page["parent_title"] = .string(parent.title) }
            result = .object(page)
        case "/api/codex/state", "/api/claude/state", "/api/deepseek/state", "/api/antigravity/state", "/api/agents/antigravity/state":
            result = ["available": true, "running": false, "status": "idle", "questions": [], "queued": [], "tasks": [],
                      "send_modes": ["send", "steer"], "capabilities_now": ["send_modes": ["send", "steer"]]]
        case "/api/codex/receipt", "/api/deepseek/receipt", "/api/claude/receipt", "/api/agents/claude/receipt", "/api/agents/antigravity/receipt":
            result = receipts[rid] ?? ["state": "unknown", "request_id": .string(rid)]
        case "/api/chat/new/state", "/api/agents/antigravity/create/state":
            result = created[rid] ?? ["state": "draft", "request_id": .string(rid)]
        case "/api/chat/files":
            guard let chat else { return missing }
            #if DEBUG
            // The current answer still has its signed-in file reference, even
            // when the full conversation listing does not include that file.
            if ProcessInfo.processInfo.arguments.contains("-TeleplyTestPDF") {
                return DemoTransport.json(["items": []])
            }
            #endif
            let requested = query["message"] ?? ""
            var used = Set<String>()
            let items = chat.messages.reversed().compactMap { entry -> JSONValue? in
                guard requested.isEmpty || entry["id"].string() == requested,
                      let file = files[entry["sample_file"].string()], used.insert(file.ref.path).inserted else { return nil }
                var fields = file.ref.pageJSON.object
                fields["message_id"] = entry["id"]
                return .object(fields)
            }
            result = ["items": .array(items)]
        case "/api/file/meta", "/api/file/text":
            guard let file = files[query["file"] ?? ""] else { return nil }
            if route == "/api/file/meta" { result = file.ref.pageJSON }
            else if file.kind == "web" { result = ["text": .string(String(decoding: file.bytes, as: UTF8.self))] }
            else { result = ["text": .string(file.name)] }
        case "/api/chats":
            let text = query["query"] ?? "", status = query["status"] ?? "all"
            let items = listed.filter { app == "all" || app == $0.app }.map(\.summary).filter {
                (text.isEmpty || $0["title"].string().localizedCaseInsensitiveContains(text) || $0["folder"].string().localizedCaseInsensitiveContains(text))
                    && DemoTransport.statusMatches($0["status"].string(), status)
            }
            result = ["items": .array(items), "has_more": false]
        case "/api/chat/projects": result = projects()
        case "/api/chat/folders": result = ["items": .array(folders)]
        case "/api/chat/new/options", "/api/agents/antigravity/options":
            // Keep simulator tests on the same capability and receipt contract as a connected computer.
            let native = route == "/api/chat/new/options"
            let app = native ? app : "antigravity"
            let desktop = native && (app == "codex" || app == "claude")
            let advanced = desktop && app == "codex"
            let choices = story.choices(app)["model"]["options"].array
            let models: [JSONValue] = choices.enumerated().map { index, row in
                let levels: [String]
                switch (app, index) {
                case ("codex", 0): levels = ["low", "medium", "high", "xhigh", "max", "ultra"]
                case ("claude", 1): levels = ["low", "medium", "high", "xhigh", "max"]
                case ("deepseek", 0): levels = ["off", "low", "high", "max"]
                case ("deepseek", 1): levels = ["low", "high", "max"]
                case ("antigravity", _): levels = ["high", "medium", "low"]
                default: levels = ["low", "medium", "high"]
                }
                return ["id": row["value"], "label": row["label"], "supports_fast": .bool(advanced && index == 0),
                        "default_effort": advanced ? "medium" : "high",
                        "efforts": .array(levels.map { ["id": .string($0), "label": .string(native ? $0 : $0.capitalized)] })]
            }
            let groups: [JSONValue] = folders.map { ["id": $0["path"], "name": $0["name"], "folders": [$0["path"]]] }
            var options: [String: JSONValue] = [
                "models": .array(models), "projects": .array(groups),
                "default_model_id": models.first?["id"] ?? "",
                "teleply_new": ["create_folder": .bool(desktop), "parent_label": "Demo Projects",
                                "plan": .bool(desktop), "managed": .bool(advanced),
                                "goal": .bool(advanced), "fast": .bool(advanced)],
                "default_project": groups.first?["id"] ?? ""
            ]
            if advanced { options["default_effort_id"] = "medium" }
            if !native {
                let asks = story.word("运行命令前问你", "Ask before running commands")
                options["permissions"] = [
                    "options": [["value": "turbo", "name": .string(story.word("全自动", "Full access")), "confirm": true,
                                 "description": .string(story.word("运行命令、改文件都不问你", "Runs commands and edits files without asking"))],
                                ["value": "auto", "name": .string(asks), "confirm": false,
                                 "description": .string(story.word("改项目里的文件不问，运行命令前先问你", "Edits project files freely, asks before commands"))]],
                    "effective_value": "auto",
                    "default_label": .string(story.word("跟电脑上的设置（现在是：运行命令前问你）", "As set on the computer (now: ask before running commands)"))
                ]
            }
            result = .object(options)
        case "/api/console/layout":
            let keys = pins.compactMap { pin in listed.first { $0.row == pin && $0.parent.isEmpty }?.key }
            var layout: [String: JSONValue] = ["pinned": .array(keys.map(JSONValue.string)), "pinned_sort": "manual", "groups": [], "chains": []]
            if query["rows"] == "1" { layout["rows"] = .object(chats.filter { keys.contains($0.key) }.mapValues(\.summary)) }
            result = .object(layout)
        default: return nil
        }
        return DemoTransport.json(result)
    }

    var missing: RelayResponse {
        DemoTransport.json(["error": .string(story.word("没找到。", "Not found."))], status: 404)
    }

    func message(_ entry: JSONValue) -> JSONValue {
        var fields = entry.object
        if let file = files[entry["sample_file"].string()] { fields["files"] = [file.ref.pageJSON] }
        fields["sample_file"] = nil
        return .object(fields)
    }

    var folders: [JSONValue] {
        var names = Set(listed.map(\.folder)).sorted().filter { !$0.isEmpty }
        if DemoDeskStory.folderCases {
            names.removeAll { $0 == story.goneFolder }
            names += [story.word("读书笔记", "Reading notes"), story.word("家庭账本", "Household budget"), story.leavingFolder]
        }
        return names.map { ["path": .string("Demo/" + $0), "name": .string($0)] }
    }

    func projects() -> JSONValue {
        let entries = listed
        let apps: [JSONValue] = DemoDesk.apps.map { app in
            let all = entries.filter { $0.app == app }
            let groups = Dictionary(grouping: all, by: \.folder)
            let projects: [JSONValue] = groups.keys.sorted().map { name in
                let items = groups[name] ?? []
                return ["key": .string(app + "-" + name), "name": .string(name), "count": .number(Double(items.count)),
                        "folder": .string(items.first?.cwd ?? ""), "projectless": .bool(name.isEmpty),
                        "updated": .number(Double(items.first?.at ?? 0)), "items": .array(items.map(\.summary))]
            }
            let display = ["codex": "Codex", "deepseek": "DeepSeek", "claude": "Claude", "antigravity": "Antigravity"]
            return ["app": .string(app), "name": .string(display[app] ?? app), "count": .number(Double(all.count)), "projects": .array(projects)]
        }
        return ["now": .number(Double(now)), "apps": .array(apps)]
    }

    mutating func find(_ query: [String: String]) -> JSONValue {
        let program = query["by"] == "program", away = query["hidden"] == "1"
        let q = query["q"] ?? "", limit = max(0, min(2_000, Int(query["limit"] ?? "") ?? 8))
        let words = q.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let sorted = chats.values.sorted { ($0.at, $0.key) > ($1.at, $1.key) }
        var named: [JSONValue] = [], other: [JSONValue] = []
        for chat in sorted where chat.program == program && hidden.contains(chat.row) == away {
            let title = chat.title.lowercased()
            let hit = words.allSatisfy { title.contains($0) }
            if !hit {
                let text = title + " " + chat.messages.map { $0["text"].string() }.joined(separator: " ").lowercased()
                guard words.allSatisfy({ text.contains($0) }) else { continue }
            }
            var fields = chat.item.object
            fields["row"] = .string(chat.row)
            fields["name"] = .string(chat.name)
            fields["object"] = .string(chat.name)
            fields["hit"] = hit ? "name" : "text"
            if program {
                fields["state"] = .string(chat.state)
                fields["started"] = .number(Double(chat.started))
                fields["now"] = .string(chat.step)
            }
            if hit { named.append(.object(fields)) } else { other.append(.object(fields)) }
        }
        let items = named + other
        var found: [String: JSONValue] = ["q": .string(q), "items": .array(Array(items.prefix(limit))), "more": .bool(items.count > limit)]
        if program {
            found["day"] = ["count": 3, "failed": 0, "known": .bool(programsAsked)]
            found["pending"] = .bool(!programsAsked)
            if limit > 0 { programsAsked = true }
        }
        return .object(found)
    }
}


private extension ComputerState {
    mutating func post(_ route: String, _ body: JSONValue) -> RelayResponse? {
        let rid = body["request_id"].string()
        let id = body["id"].string(), key = body["key"].string()
        switch route {
        case "/api/chat/new", "/api/agents/antigravity/create", "/api/console/sidechat/create":
            return create(route, body, rid)
        case "/api/chat/check": return DemoTransport.json(["delivered": true, "queued": false])
        case "/api/codex/send", "/api/deepseek/send", "/api/chat/send", "/api/agents/antigravity/send", "/api/agents/claude/send":
            let source = body["app"].string()
            let app = route == "/api/chat/send" ? (source.isEmpty ? "claude" : source) : String(route.split(separator: "/").dropLast().last ?? "")
            return send(app + ":" + id, body, rid)
        case "/api/desk/answer": return answer(key, body, rid)
        case "/api/desk/pin", "/api/desk/name", "/api/desk/hide": return edit(route, body)
        case "/api/chat/archive", "/api/chat/unarchive": return archive(body["app"].string() + ":" + id, route.hasSuffix("/archive"))
        case "/api/desk/look", "/api/desk/warm", "/api/desk/seen", "/api/desk/stop", "/api/desk/set", "/api/desk/queue":
            break
        default: return nil
        }
        guard var chat = chats[key] else { return missing }
        var result: JSONValue = ["ok": true]
        switch route {
        case "/api/desk/look": hidden.remove(chat.row)
        case "/api/desk/seen":
            if !chat.seen {
                chat.seen = true
                chat.version += 1
            }
        case "/api/desk/stop":
            if chat.active {
                chat.state = "stopped"
                chat.latest = story.word("停下了", "Stopped")
                chat.job = nil
                chat.question = nil
                chat.at = now
                chat.version += 1
            }
            result = ["ok": true, "how": "now"]
        case "/api/desk/set":
            let choices = story.choices(chat.app)
            for field in ["model", "permission", "effort", "speed"] where body.has(field) {
                let value = body[field].string()
                let offered = field == "effort" ? choices["model"]["options"].array.flatMap { $0["efforts"].array } : choices[field]["options"].array
                chat.picks[field] = offered.first { $0["value"].string() == value }
                    ?? ["value": .string(value), "label": .string(value)]
            }
            chat.version += 1
            result = ["ok": true, "when": "now"]
        case "/api/desk/queue":
            guard let index = chat.queue.firstIndex(where: { $0["id"].string() == id }) else { return missing }
            let entry = chat.queue.remove(at: index)
            let request = entry["rid"].string()
            let deliver = body["do"] == "now"
            if deliver {
                chat.append("user", entry["text"].string(), now, rid: request)
                chat.begin(story.next(chat.id), at: now, rid: request)
            }
            chat.version += 1
            receipt(chat, request, deliver ? "accepted" : "cancelled")
            result = ["ok": true, "rid": .string(request)]
        default: break
        }
        chats[key] = chat
        return DemoTransport.json(result)
    }

    mutating func edit(_ route: String, _ body: JSONValue) -> RelayResponse {
        let asked = body["id"].string(), on = body["on"].bool()
        // A thread names one conversation, whatever stands under it.
        let id = route == "/api/desk/name" && asked.hasPrefix("thread:") ? String(asked.dropFirst("thread:".count)) : asked
        let rowID = chats[id]?.row ?? id
        let members = chats.values.filter { $0.row == rowID }
        guard !members.isEmpty else { return missing }
        switch route {
        case "/api/desk/pin":
            let before = body["before"].string()
            if on, !before.isEmpty, !pins.contains(before) {
                return DemoTransport.json(["error": .string(story.word("那一行不在了。", "That row is gone."))], status: 400)
            }
            pins.removeAll { $0 == rowID }
            if on {
                let index = body.has("before") ? (pins.firstIndex(of: before) ?? pins.count) : 0
                pins.insert(rowID, at: index)
            }
            return DemoTransport.json(["ok": true, "id": .string(id), "pinned": .bool(on)])
        case "/api/desk/hide":
            if on { hidden.insert(rowID) } else { hidden.remove(rowID) }
            return DemoTransport.json(["ok": true, "id": .string(id), "hidden": .bool(on)])
        default:
            let name = body["name"].string()
            for var chat in members where id == rowID || chat.key == id {
                if id == rowID && members.count > 1 {
                    chat.name = name
                } else {
                    let parts = name.components(separatedBy: " · ")
                    chat.name = parts.first ?? name
                    chat.matter = parts.dropFirst().joined(separator: " · ")
                }
                chat.version += 1
                chats[chat.key] = chat
            }
            return DemoTransport.json(["ok": true, "id": .string(id), "name": .string(name)])
        }
    }

    /// Put away with all that stands under it, and back again.
    mutating func archive(_ key: String, _ away: Bool) -> RelayResponse {
        guard let chat = chats[key] else { return missing }
        if away, chat.active {
            return DemoTransport.json(["error": .string(story.word("这个对话正在运行，先停止这一轮再归档", "Stop this turn before archiving the conversation."))], status: 400)
        }
        for other in chats.values where other.key == key || other.parent == key { chats[other.key]?.archived = away }
        return DemoTransport.json(["ok": true, "app": .string(chat.app), "id": .string(chat.id), "archived": .bool(away)])
    }

    mutating func answer(_ key: String, _ body: JSONValue, _ rid: String) -> RelayResponse {
        let ok: JSONValue = ["ok": true, "text": ""]
        if !rid.isEmpty, answered[rid] == body { return DemoTransport.json(ok) }
        guard var chat = chats[key], let card = chat.question, card["qid"] == body["qid"] else {
            return DemoTransport.json(["reason_code": "pending_gone", "error": .string(story.word("这题已经答过了。", "Already answered."))], status: 409)
        }
        guard card["id"] == body["pending_id"] else {
            return DemoTransport.json(["reason_code": "pending_changed", "card": card, "error": .string(story.word("问题变了，请再看一眼。", "The question has changed. Please check it again."))], status: 409)
        }
        let selection = body["answers"]["choice"]
        let keys = body.has("option_keys") ? body["option_keys"] : selection["keys"]
        let choice = body.has("option_key") ? body["option_key"] : keys[0]
        let option = card["questions"][0]["options"].array.first { $0["key"] == choice }
        let text = body["text"].string(or: selection["text"].string()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard keys.array.count <= 1, option != nil || (!text.isEmpty && card["free_text_where"] == "here") else {
            return DemoTransport.json(["error": .string(story.word("选一个答案。", "Choose an answer."))], status: 400)
        }
        chat.append("user", option?["label"].string() ?? text, now, rid: rid)
        if chat.id == "disk" {
            chat.question = nil
            chat.at = now
            chat.version += 1
            if choice == "deny" {
                chat.state = "stopped"
                chat.job = nil
                chat.latest = story.word("两个文件夹都没删。", "Both folders are untouched.")
                chat.append("assistant", chat.latest, now)
            } else {
                chat.state = "running"
                chat.due = now + chat.interval
            }
        } else {
            let task = option == nil ? story.next(chat.id) : story.after(chat.id, choice.string())
            chat.begin(task, at: now, rid: rid, continuing: true)
        }
        chats[key] = chat
        hidden.remove(chat.row)
        if !rid.isEmpty { answered[rid] = body }
        return DemoTransport.json(ok)
    }

    mutating func create(_ route: String, _ body: JSONValue, _ rid: String) -> RelayResponse {
        if !rid.isEmpty, let previous = created[rid] { return DemoTransport.json(previous) }
        let side = route == "/api/console/sidechat/create"
        let parent = body["parent"]
        let original = side ? chats[parent["app"].string() + ":" + parent["id"].string()] : nil
        if side && original == nil { return missing }
        let requested = body["app"].string()
        let app = route == "/api/agents/antigravity/create" ? "antigravity" : requested.isEmpty ? "codex" : requested
        let id = (side ? "side-" : "new-") + String(chats.count + 1)
        let text = body["text"].string()
        let line = DeskWords.oneLine(text)
        let words = line.count > 26 ? line.prefix(25) + "…" : line
        let title = words.isEmpty ? story.word("新的一件", "Something new") : words
        let path = body["folder"].string().replacingOccurrences(of: "\\", with: "/")
        let name = body["new_folder"].string()
        if DemoDeskStory.folderCases, name.isEmpty, path.hasSuffix("/" + story.leavingFolder) {
            return DemoTransport.json(["state": "failed", "not_submitted": true, "can_retry": false,
                                       "message": "文件夹已移除或不存在，请重新选择项目文件夹"])
        }
        let folder = name.isEmpty ? (body["projectless"].bool() ? "" : String(path.split(separator: "/").last ?? "")) : name
        var chat = DemoDeskChat(id: id, app: app, name: original?.name ?? title, matter: side ? title : "",
                                folder: original?.folder ?? folder, at: now)
        chat.parent = original?.key ?? ""
        chat.row = original?.row ?? (threads ? "thread:" : "one:") + chat.key
        chat.picks = story.defaults(app)
        for key in ["model", "effort", "speed"] {
            let value = body["settings"][key].string()
            if !value.isEmpty { chat.picks[key] = ["value": .string(value), "label": .string(value)] }
        }
        let quote = side ? quoted(body["quote"].string(), limit: 4_000) : ""
        chat.append("user", quote + text, now, rid: rid)
        chat.begin(story.next(id), at: now, rid: rid)
        hidden.remove(chat.row)
        chats[chat.key] = chat
        var fields = chat.summary.object
        fields["ok"] = true
        fields["request_id"] = .string(rid)
        fields["state"] = "accepted"
        if body["settings"].isObject { fields["settings"] = body["settings"] }
        if !name.isEmpty { fields["folder"] = .string(name) }
        if !rid.isEmpty { created[rid] = .object(fields) }
        if side { return DemoTransport.json(.object(fields)) }
        return DemoTransport.json(["request_id": .string(rid), "state": "creating"])
    }

    @discardableResult
    mutating func receipt(_ chat: DemoDeskChat, _ rid: String, _ delivery: String) -> JSONValue {
        let accepted = delivery == "accepted"
        let result: JSONValue = ["ok": true, "accepted": .bool(delivery != "cancelled"), "request_id": .string(rid),
                                 "accepted_at": .number(Double(now)), "delivery_state": .string(delivery)]
        if !rid.isEmpty {
            receipts[rid] = ["id": .string(chat.id), "request_id": .string(rid), "state": .string(delivery), "result": result,
                             "delivered": .bool(accepted), "queued": .bool(delivery == "queued"), "stage": .string(delivery)]
        }
        return result
    }

    mutating func send(_ key: String, _ body: JSONValue, _ rid: String) -> RelayResponse {
        guard var chat = chats[key] else { return missing }
        if let known = receipts[rid] { return DemoTransport.json(known["result"]) }
        let queued = chat.active && ["queue", "after_turn"].contains(body["intent"].string())
        if queued {
            chat.queue.append(["id": .string(rid), "rid": .string(rid), "text": body["text"], "when": "after", "can": ["now", "drop"]])
            chat.version += 1
        } else {
            chat.append("user", body["text"].string(), now, rid: rid)
            let steering = chat.state == "running"
            chat.begin(story.next(chat.id), at: now, rid: rid, continuing: steering)
        }
        hidden.remove(chat.row)
        chats[key] = chat
        return DemoTransport.json(receipt(chat, rid, queued ? "queued" : "accepted"))
    }
}
