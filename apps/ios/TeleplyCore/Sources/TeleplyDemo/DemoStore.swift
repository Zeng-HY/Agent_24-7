import Foundation
import TeleplyModel

public enum RecordingPhase: Equatable, Sendable {
    case preparing, waiting, testing, done, stopped
}

/// Local computer and conversation fixtures for the overseas storefront.
public struct DemoStore: Sendable {
    private let language: DemoSite
    public init(english: Bool) { language = DemoSite(english: english) }

    public private(set) var turn = 0
    var recording: RecordingPhase?
    public init(english: Bool, recordingTurn: Int) {
        self.init(english: english)
        turn = recordingTurn
        recording = .preparing
    }

    public var recordingComputer: Computer { computers[0] }
    public static let retryID = "retry"
    private var retryStatus: String {
        switch recording {
        case .preparing, .testing: "running"
        case .stopped: "stopped"
        case .done: "idle"
        default: "waiting"
        }
    }
    private var retryPreview: String {
        switch recording {
        case .preparing: word("正在检查重试逻辑", "Checking the retry logic")
        case .testing: word("正在跑命令 npm test -- retry", "Running npm test -- retry")
        case .done: word("测试都过了：断网后重试只写入一条笔记。", "All tests passed. Retrying after reconnecting wrote just one note.")
        case .stopped: word("已停止测试。", "Tests stopped.")
        default: word("等你批准运行测试", "Ready to run the tests")
        }
    }

    private func word(_ zh: String, _ en: String) -> String { language.word(zh, en) }
    var computers: [Computer] { language.computers }
    var project: String { word("离线笔记", "Offline Notes") }
    public var approvalTitle: String { word("验证断网重试", "Test offline retries") }
    public var recordingWorkingNotice: String { word("Codex 在跑", "Codex is working") }
    public var recordingDoneNotice: String { word("做完了", "All done") }
    public var approvalNotice: String { word("Codex 正在等你批准测试", "Codex is waiting to run the tests") }
    public var dictated: String { word("再测一下断网重连，", "Test reconnecting offline, ") }
    public var partial: String { word("看看笔记有没有重复。", "and check for duplicate notes.") }
    let apps = ["codex", "claude", "antigravity"]
    public var retryRow: JSONValue { rows.first { $0["id"].string() == Self.retryID } ?? .null }
    public var retryMessages: [JSONValue] { messages(chat: Self.retryID) }
    public var retryControl: JSONValue { state(chat: Self.retryID, selected: "") }
    var rows: [JSONValue] {
        func row(_ id: String, _ app: String, _ title: String, _ preview: String, _ status: String, _ minutes: Int64) -> JSONValue {
            DemoData.row(id, title, project, preview, status, app, language.now - minutes * 60_000,
                         status == "running" ? ["turn_started": .number(Double(id == Self.retryID && recording != nil ? turn : DemoData.startedSeconds)), "step": "run"] : [:])
        }
        return [
            row("conflict", "claude", word("处理笔记冲突", "Resolve note conflicts"), question, "waiting", 1),
            row(Self.retryID, "codex", approvalTitle, retryPreview, retryStatus, 2),
            row("index", "antigravity", word("加快全文搜索", "Speed up note search"), word("正在比较索引耗时", "Comparing index timings"), "running", 3),
            row("draft", "codex", word("恢复未保存的草稿", "Recover unsaved drafts"), word("草稿会在重启后恢复", "Drafts now survive a restart"), "idle", 15),
            row("export", "claude", word("导出笔记目录", "Export the note index"), word("目录已按日期分组", "Entries are grouped by date"), "idle", 28),
            row("tags", "antigravity", word("合并重复标签", "Merge duplicate tags"), word("已保留所有笔记链接", "All note links are preserved"), "idle", 45)
        ]
    }
    private var question: String { word("两台设备都改过笔记时怎么保存？", "How should we save conflicting edits?") }
    func messages(chat: String) -> [JSONValue] {
        guard let row = rows.first(where: { $0["id"].string() == chat }) else { return [] }
        let request: String
        switch chat {
        case "conflict":
            request = word("手机和电脑离线改了同一条笔记。同步时别丢掉任何一边的修改。",
                           "Keep both edits when the phone and computer change the same note offline.")
        case "retry":
            request = word("连接恢复时会重发笔记。帮我确认重试不会插入两条记录。",
                           "Notes are sent again after reconnecting. Check that a retry never inserts a second copy.")
        case "index":
            request = word("笔记多了以后搜索有点慢。比较一下加索引前后的耗时。",
                           "Search slows down as notes accumulate. Compare timings before and after indexing.")
        default: request = row["title"].string()
        }
        var result = [DemoData.message("request", "user", request)]
        if chat == Self.retryID, recording == .testing || recording == .done {
            result.append(DemoData.message("retry-command", "tool", "npm test -- retry",
                ["title": "npm test -- retry", "tool": "shell", "tool_status": .string(recording == .done ? "completed" : "in_progress")]))
            if recording == .done { result.append(DemoData.message("retry-result", "assistant", retryPreview)) }
        } else if chat == "index" {
            for (id, title, status) in [("read", word("读取索引结构", "Read the index schema"), "completed"),
                                        ("shell", word("比较搜索耗时", "Benchmark search latency"), "in_progress")] {
                result.append(DemoData.message(id, "tool", title, ["tool": .string(id), "title": .string(title), "tool_status": .string(status)]))
            }
        } else {
            result.append(DemoData.message("reply", "assistant", row["preview"].string()))
        }
        return result
    }

    func state(chat: String, selected: String) -> JSONValue {
        if chat == Self.retryID, recording != nil, recording != .waiting {
            let running = retryStatus == "running"
            return ["available": true, "running": .bool(running), "status": .string(retryStatus),
                    "turn_started": .number(Double(running ? turn : 0)), "step": .string(running ? "run" : ""), "questions": []]
        }
        let running = chat == "index"
        var result: [String: JSONValue] = ["available": true, "running": .bool(running),
            "status": .string(running ? "running" : ["retry", "conflict"].contains(chat) ? "waiting" : "idle"),
            "turn_started": .number(running ? Double(DemoData.startedSeconds) : 0),
            "step": .string(running ? "run" : ""), "questions": []]
        if chat == "conflict" {
            result["action_revision"] = "conflict-1"
            result["prompt"] = ["title": .string(question), "choices": [
                ["label": .string(word("保留两份", "Keep both copies")), "description": .string(word("给冲突版本加上日期", "Date the conflicting copy")), "token": "t-choice-1", "pressed": .bool(selected == "t-choice-1")],
                ["label": .string(word("合并段落", "Merge paragraphs")), "description": .string(word("标出重叠的修改", "Flag overlapping edits")), "token": "t-choice-2", "pressed": .bool(selected == "t-choice-2")]]]
        } else if chat == "retry" {
            result["questions"] = [["id": "retry-tests", "kind": "approval", "status": "pending", "turn_id": "retry-turn",
                "answer_revision": "v1", "answerable": true, "approval_type": "command", "command": "npm test -- retry",
                "reason": .string(word("检查重连后是否重复写入笔记。", "Check for duplicate writes after reconnecting."))]]
        }
        return .object(result)
    }

    var fileText: String {
        word("# 断网重试\n\n断开网络后保存一条笔记，再恢复连接。\n\n## 验收条件\n\n- 待同步队列清空。\n- 服务器只收到一条笔记。", "# Offline retries\n\nSave a note offline, then reconnect.\n\n## Acceptance criteria\n\n- The sync queue drains.\n- The server receives exactly one note.")
    }
    var file: JSONValue {
        let name = word("重试检查.md", "retry-checks.md")
        return ["id": "store-md", "name": .string(name), "kind": "text", "view": "markdown", "path": .string("notes/" + name), "state": "current", "size": .number(Double(fileText.utf8.count))]
    }
    var tree: JSONValue {
        let groups: [JSONValue] = apps.map { app in
            let items = rows.filter { $0["app"].string() == app }
            let name = app == "claude" ? "Claude" : app == "codex" ? "Codex" : "Antigravity"
            return ["app": .string(app), "name": .string(name), "count": .number(Double(items.count)),
                    "projects": [["key": .string(app + "-notes"), "name": .string(project), "folder": "notes",
                                  "count": .number(Double(items.count)), "items": .array(items)]]]
        }
        return ["now": .number(Double(language.now)), "apps": .array(groups)]
    }
}
