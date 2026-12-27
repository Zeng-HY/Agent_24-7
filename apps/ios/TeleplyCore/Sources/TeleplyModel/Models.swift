/// A computer on the account (GET /account/state devices).
public struct Computer: Sendable, Equatable, Identifiable {
    public let id: String
    public var label: String
    public var connectable: Bool

    public init(id: String, label: String, connectable: Bool) {
        self.id = id
        self.label = label
        self.connectable = connectable
    }
}

public struct Account: Sendable, Equatable {
    public var plan = "free"
    public var proUntil: Double = 0
    public var voice = VoiceUsage(.null)
    public var devices: [Computer]
    public var email: String

    public init(devices: [Computer], email: String) {
        self.devices = devices
        self.email = email
    }
}

/// A conversation row (Android Models.kt Chat). [app] is the source ("" when a single-source list did not say);
/// [updated] and [created] are milliseconds. A row may carry [children] that fold under it (DeepSeek subagents, one-shot sessions
/// a script started from it), [childCount] in all; a [group] row (DeepSeek's 未分组的会话) only folds and opens
/// nothing. A child row has a [kind] ("subagent" or another) and its [parent].
public struct Chat: Sendable, Hashable, Identifiable {
    public let id: String
    public var title: String
    public var folder: String = ""
    public var preview: String = ""
    public var status: String = ""
    public var app: String = ""
    public var updated: Int64 = 0
    public var created: Int64 = 0
    public var group: Bool = false
    public var kind: String = ""
    public var parent: String = ""
    public var readable: Bool? = nil
    public var parentApp: String = ""
    public var delegatedFromTitle: String = ""
    public var parentTitle: String = ""
    public var branches: [Chat] = []
    public var branchCount = 0
    public var branchLabel: String? {
        switch kind {
        case "fork": return "分叉"
        case "side_chat": return "侧边"
        case "side_session": return "子会话"
        default: return nil
        }
    }

    public var children: [Chat] = []
    public var childCount: Int = 0
    public var childRunning: Int = 0
    /// 0.6.4: the running turn's own start and end, Unix seconds (0 when the computer does not know).
    public var turnStarted: Int64 = 0
    public var turnEnded: Int64 = 0
    /// 0.6.4: what it is doing (edit | run | search | read).
    public var step: String = ""

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// One message. [phase] is commentary / final_answer / thinking for assistant text; [request] is a user message's
/// client_request_id; [details] keeps the fields the timeline cards read (Android MessageDetails).
public struct Message: Sendable, Equatable, Identifiable {
    public let id: String
    public var role: String
    public var text: String
    public var truncated: Bool = false
    /// The whole message's length as the computer counts it; with [truncated], what 展开全文 says.
    public var length: Int = 0
    public var kind: String = ""
    public var status: String = ""
    public var order: Double? = nil
    public var aliases: [String] = []
    public var details: JSONValue = [:]
    public var phase: String = ""
    public var request: String = ""
    /// 0.6.4: the turn this message belongs to, Unix seconds of its start and end.
    public var turnStarted: Int64 = 0
    public var turnEnded: Int64 = 0
    /// §5.1: the files this answer names, as the computer listed them. An empty list too means a newer computer; nil
    /// is an older one, whose answers keep 0.9.0's way of showing links. [fileNotes] say why a file-like link could not
    /// be given (§6.4).
    public var files: [FileRef]? = nil
    public var fileNotes: [FileNote] = []

    public init(id: String, role: String, text: String) {
        self.id = id
        self.role = role
        self.text = text
    }
}

/// [meta] carries page-level fields, e.g. a conversation's title, folder, status and runtime.
public struct Page<Item: Sendable & Equatable>: Sendable, Equatable {
    public var items: [Item]
    public var cursor: String?
    public var hasMore: Bool
    public var hasNewer: Bool = false
    public var reset: Bool = false
    public var meta: JSONValue = [:]

    public init(items: [Item], cursor: String?, hasMore: Bool, hasNewer: Bool = false, reset: Bool = false, meta: JSONValue = [:]) {
        self.items = items
        self.cursor = cursor
        self.hasMore = hasMore
        self.hasNewer = hasNewer
        self.reset = reset
        self.meta = meta
    }
}

/// Which conversation something belongs to (Android ChatKey): sign-in scope, computer, source and conversation.
/// Drafts, sends and reading positions never cross from one key to another (spec B01).
public struct ChatKey: Hashable, Sendable {
    public var scope: String
    public var device: String
    public var app: String
    public var chat: String

    public init(scope: String, device: String, app: String, chat: String) {
        self.scope = scope
        self.device = device
        self.app = app
        self.chat = chat
    }
}

/// A row's key in the list: its source and id.
public func rowKey(_ chat: Chat) -> String {
    chat.app + ":" + chat.id
}

/// Whether [a] comes after [b] in the computer's order for [sort] (chat_history.py sort_key): newest first, then app, then id.
public func sortsAfter(_ a: Chat, _ b: Chat, sort: String) -> Bool {
    let order = { (chat: Chat) in sort == "created" ? chat.created : chat.updated }
    if order(a) != order(b) { return order(a) < order(b) }
    return (a.app, a.id) > (b.app, b.id)
}

/// How long a row this phone moved to the front keeps that place when the computer's list does not show the change.
public let promotionKeepMs: Int64 = 30_000

/// A row this phone moved to the front itself (it sent to it, or made it) before the computer's list said so.
/// [before] is the row's `updated` as the computer last gave it (nil for a conversation the list did not have);
/// [created] is the row shown until the computer lists the new conversation.
public struct ChatPromotion: Sendable, Equatable {
    public var app: String
    public var id: String
    public var stamp: Int64
    public var before: Int64?
    public var created: Chat?
    public var expires: Int64

    public init(app: String, id: String, stamp: Int64, before: Int64?, created: Chat?, expires: Int64) {
        self.app = app
        self.id = id
        self.stamp = stamp
        self.before = before
        self.created = created
        self.expires = expires
    }

    public var key: String { app + ":" + id }
}

/// Whether the computer's first page already shows what the promotion stood in for.
public func promotionCaughtUp(_ promotion: ChatPromotion, page: [Chat]) -> Bool {
    guard let row = page.first(where: { $0.app == promotion.app && $0.id == promotion.id }) else { return false }
    guard let before = promotion.before else { return true }
    return row.updated > before
}

/// [rows] with the promoted row in front: first under 更新时间; under 创建时间 a listed row keeps its place and only
/// a new one ([created], when [insert]) goes first. The other rows keep their order.
public func promotedRows(_ rows: [Chat], _ promotion: ChatPromotion, sort: String, insert: Bool) -> [Chat] {
    var rows = rows
    if let index = rows.firstIndex(where: { $0.app == promotion.app && $0.id == promotion.id }) {
        var row = rows[index]
        if row.updated < promotion.stamp { row.updated = promotion.stamp }
        if sort == "created" {
            rows[index] = row
        } else {
            rows.remove(at: index)
            rows.insert(row, at: 0)
        }
    } else if insert, var row = promotion.created {
        if row.updated < promotion.stamp { row.updated = promotion.stamp }
        rows.insert(row, at: 0)
    }
    return rows
}

/// The computer broke the contract (wrong identity, source or path), with Android's words for it.
public struct ReadFailure: Error, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// org.json getString: present and not null, or the read fails.
func requiredString(_ json: JSONValue, _ key: String) throws -> String {
    guard json.has(key) else { throw RelayError.unreadable }
    return json[key].string()
}

public func parseChat(_ json: JSONValue) throws -> Chat {
    var chat = Chat(id: try requiredString(json, "id"), title: json["title"].string().isEmpty ? "未命名对话" : json["title"].string())
    chat.folder = json["folder"].string()
    chat.preview = json["preview"].string()
    chat.status = json["status"].string()
    chat.app = json["app"].string()
    chat.updated = json["updated"].int64()
    chat.created = json["created"].int64()
    chat.group = json["group"].bool()
    chat.kind = json["kind"].string()
    chat.parent = json["parent"].string()
    if case .bool(let flag) = json["readable"] { chat.readable = flag }
    chat.parentApp = json["parent_app"].string()
    chat.delegatedFromTitle = json["delegated_from"]["title"].string()
    chat.parentTitle = json["parent_title"].string()
    chat.branches = try json["branches"].array.map(parseChat)
    chat.branchCount = max(chat.branches.count, json["branch_count"].int())
    chat.children = try json["children"].array.map(parseChat)
    chat.childCount = json["child_count"].int()
    chat.childRunning = json["child_running"].int()
    chat.turnStarted = json["turn_started"].int64()
    chat.turnEnded = json["turn_ended"].int64()
    chat.step = json["step"].string()
    return chat
}

/// Fields a message keeps besides its text: a tool step's title and changes; Claude's checklist (plan: items),
/// next-step box (next: tool_id, recap, ask, actions, open) and proposed task (task: title, brief, offer); a
/// DeepSeek subagent (subagent: child, label, status); a message from another conversation (origin) and thinking;
/// when the record wrote it (time), which ties a Claude send's pictures to it (sentPictures); a line that no person wrote
/// (note); and the pictures a user message carries itself (images, handoff 11-26 §8.2).
let messageDetails = ["tool", "title", "changes", "activity_turn", "items", "tool_id", "recap", "ask", "actions", "blocked", "open",
                      "brief", "offer", "label", "child", "status", "mode", "origin", "thinking", "source_id", "time", "images", "note"]

/// What a program put into the conversation, not the person: a background command is through, a helper has reported (the
/// computer's chats.py machine_note).
public func isNote(_ message: Message) -> Bool { message.role == "event" && message.details["note"].bool() }

/// What stands in the one line about how it got there, until that is unfolded: tool records, notes of a program, and commentary
/// or thinking that is not a question or an approval.
public func isProcess(_ message: Message) -> Bool {
    message.role == "tool" || isNote(message) || message.role == "assistant" && ["commentary", "thinking"].contains(message.phase)
        && !message.kind.contains("question") && !message.kind.contains("approval")
}

public func parseMessage(_ json: JSONValue) throws -> Message {
    var message = Message(id: try requiredString(json, "id"), role: json["role"].string(), text: json["text"].string())
    message.truncated = json["truncated"].bool()
    message.length = json["length"].int()
    message.kind = json["kind"].string()
    message.status = json["tool_status"].string()
    message.order = json.has("order") ? json["order"].double() : nil
    message.aliases = json["projection_aliases"].array.map { $0.string() }
    var details: [String: JSONValue] = [:]
    for key in messageDetails where json.object[key] != nil { details[key] = json[key] }
    message.details = .object(details)
    message.phase = json["phase"].string()
    message.request = json["client_request_id"].string()
    message.turnStarted = json["turn_started"].int64()
    message.turnEnded = json["turn_ended"].int64()
    // §5.1: an answer carries `files`, an empty list too, once the computer knows about file previews; no field at all
    // is an older computer, and every link then goes the way it did in 0.9.0.
    if json.has("files") {
        message.files = json["files"].array.map(parseFileRef)
        message.fileNotes = json["file_notes"].array.map(parseFileNote)
    }
    return message
}

/// Server transcript order is authoritative: never sort by arrival time or merge by equal text (spec B02).
public func mergeMessages(_ old: [Message], _ incoming: [Message], prepend: Bool) -> [Message] {
    let replacements = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    let seen = Set(old.map(\.id))
    var added = Set<String>()
    let fresh = incoming.filter { !seen.contains($0.id) && added.insert($0.id).inserted }
    let existing = old.map { replacements[$0.id] ?? $0 }
    return prepend ? fresh + existing : existing + fresh
}

/// Messages 展开全文 made whole stay whole when a later read brings them cut short again, unless one has grown
/// since (web reading-ui.js merge).
public func keepWhole(_ messages: [Message], _ whole: [String: Message]) -> [Message] {
    guard !whole.isEmpty else { return messages }
    return messages.map { message in
        guard message.truncated, let full = whole[message.id], full.length >= message.length else { return message }
        var kept = message
        kept.text = full.text
        kept.truncated = false
        return kept
    }
}

/// The words of 展开全文 (web reading-ui.js): with the whole length when the computer gave it.
public func expandLabel(_ message: Message, language: String = Labels.language) -> String {
    let english = language.hasPrefix("en")
    if message.length > 0 {
        return english ? "Show Full Text (\(message.length) characters)" : "展开全文（\(message.length) 字）"
    }
    return english ? "Show Full Text" : "展开全文"
}
