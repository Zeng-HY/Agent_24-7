import Foundation

/// A first message sent (spec 4.4; Android NewJob, web new-chat-ui.js jobs). The sheet is free again at once; the
/// job is followed on its own page while that is open, as a row above the list otherwise. [pending] is the
/// computer's latest word on it (chat/new and chat/new/state); [note] why it could not be asked just now.
/// [created] is milliseconds. [makes]: the computer can make a folder for it.
public struct NewJob: Codable, Sendable, Equatable, Identifiable {
    public var request: String
    public var app: String
    public var folder: String
    public var projectless: Bool
    public var label: String
    public var text: String
    public var references: JSONValue
    public var images: JSONValue
    public var body: JSONValue
    public var pending: JSONValue
    public var created: Int64
    public var note: String
    public var makes: Bool

    public init(request: String, app: String, folder: String, projectless: Bool, label: String, text: String,
                references: JSONValue = [], images: JSONValue = [], body: JSONValue, pending: JSONValue, created: Int64, note: String = "",
                makes: Bool = false) {
        self.request = request
        self.app = app
        self.folder = folder
        self.projectless = projectless
        self.label = label
        self.text = text
        self.references = references
        self.images = images
        self.body = body
        self.pending = pending
        self.created = created
        self.note = note
        self.makes = makes
    }

    /// One kept by an earlier version of the app says nothing about [makes].
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        request = try fields.decode(String.self, forKey: .request)
        app = try fields.decode(String.self, forKey: .app)
        folder = try fields.decode(String.self, forKey: .folder)
        projectless = try fields.decode(Bool.self, forKey: .projectless)
        label = try fields.decode(String.self, forKey: .label)
        text = try fields.decode(String.self, forKey: .text)
        references = try fields.decode(JSONValue.self, forKey: .references)
        images = try fields.decode(JSONValue.self, forKey: .images)
        body = try fields.decode(JSONValue.self, forKey: .body)
        pending = try fields.decode(JSONValue.self, forKey: .pending)
        created = try fields.decode(Int64.self, forKey: .created)
        note = try fields.decode(String.self, forKey: .note)
        makes = try fields.decodeIfPresent(Bool.self, forKey: .makes) ?? false
    }

    public var id: String { request }
    /// The page shown for it until the conversation exists (web preview_id).
    public var preview: String { "new:" + request }
    public var state: String { pending["state"].string() }
    public var problem: Bool { state == "failed" || state == "unconfirmed" }
    public var createdID: String { pending["id"].string() }
    public var accepted: Bool { state == "accepted" && !createdID.isEmpty }
    private var requestedOptions: [String] {
        ["mode", "managed", "goal", "speed"].filter { body["settings"].has($0) }
    }

    /// Some servers only put the conversation id and folder in chat/new/state.
    /// Read live settings for missing fields only. A contradictory receipt wins.
    public var needsLiveSettings: Bool {
        pending["needs_settings_check"] == true && !createdID.isEmpty && requestedOptions.contains { !pending["settings"].has($0) }
    }

    public mutating func verifyLiveSettings(_ control: Control) {
        guard needsLiveSettings, control.available else { return }
        let raw = control.raw
        let settings = raw["settings"]
        var actual = pending["settings"].object
        for key in requestedOptions where !pending["settings"].has(key) {
            switch key {
            case "mode":
                if app == "claude", !raw["mode_label"].string().isEmpty {
                    if chipLabels(app: app, raw: raw, saved: [:]).plan { actual[key] = "plan" }
                } else if settings["mode"] == "plan" { actual[key] = "plan" }
            case "managed":
                if raw["managed"] == true { actual[key] = true }
            case "goal":
                let actions = raw["mobile_actions"]
                let objective = actions["goal"]["objective"].string().trimmingCharacters(in: .whitespacesAndNewlines)
                if actions["goal_known"] == true && !objective.isEmpty && objective == text.trimmingCharacters(in: .whitespacesAndNewlines) {
                    actual[key] = true
                }
            case "speed":
                if settings.has("speed") { actual[key] = settings["speed"] }
                else if let tier = settings.object["service_tier"] {
                    if tier == "priority" || tier == "fast" { actual[key] = "fast" }
                    if tier.isNull || tier == "default" || tier == "standard" { actual[key] = "standard" }
                }
            default: break
            }
        }
        var fields = pending.object
        fields["settings"] = .object(actual)
        fields["state"] = "accepted"
        fields["message"] = nil
        fields["needs_settings_check"] = nil
        receive(.object(fields), fromState: true)
    }

    /// A POST may return before the computer has applied anything. Keep its actual
    /// settings across sparse state polls, never copy requested values into a receipt.
    public mutating func receive(_ reply: JSONValue, fromState: Bool) {
        let echoed = reply["request_id"].string()
        let source = reply["app"].string()
        let id = reply["id"].string()
        guard (echoed.isEmpty || echoed == request), (source.isEmpty || source == app),
              (id.isEmpty || createdID.isEmpty || id == createdID) else {
            note = Labels.pick("回执身份不匹配，请核对结果", english: "The reply is about another message. Please check.")
            var kept = pending.object
            kept["state"] = "unconfirmed"
            kept["can_submit"] = false
            kept["needs_settings_check"] = nil
            pending = .object(kept)
            return
        }
        note = ""
        var fields = reply.object
        fields["needs_settings_check"] = nil
        let state = reply["state"].string()
        if state == "failed" {
            pending = reply
            return
        }
        if state == "draft" && createdID.isEmpty {
            let said = Labels.pick("电脑上没有这条消息，再发一次不会重复", english: "The computer has no such message. Sending again won’t duplicate it.")
            pending = ["state": "unconfirmed", "can_submit": true, "message": .string(said)]
            return
        }
        if !createdID.isEmpty {
            fields["id"] = .string(createdID)
            fields["can_submit"] = false
        }
        let wanted = body["settings"]
        let keys = requestedOptions
        let folderName = body["new_folder"].string()
        let extended = !keys.isEmpty || !folderName.isEmpty
        if extended {
            var actual = pending["settings"].object
            for key in keys where state == "accepted" {
                if let value = reply["settings"].object[key] ?? fields[key] { actual[key] = value }
            }
            fields["settings"] = .object(actual)
            if reply["folder"].string().isEmpty { fields["folder"] = pending["folder"] }
            if state == "accepted" {
                let actualFolder = fields["folder"]?.string().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
                let confirmed = keys.allSatisfy { actual[$0] == wanted[$0] }
                    && (folderName.isEmpty || actualFolder.caseInsensitiveCompare(folderName) == .orderedSame)
                if !fromState || !confirmed {
                    fields["state"] = fromState ? "unconfirmed" : "dispatching"
                    fields["can_submit"] = false
                    if fromState {
                        fields["needs_settings_check"] = true
                        fields["message"] = .string(Labels.pick("电脑已接收首句，但未确认所选设置或文件夹。请打开对话核对，勿重复发送。",
                                                               english: "Message received, but the settings or folder aren’t confirmed. Check the conversation before sending again."))
                    }
                }
            }
        }
        if state.isEmpty || state == "draft" || (state == "accepted" && id.isEmpty && createdID.isEmpty) {
            fields["state"] = "unconfirmed"
            fields["can_submit"] = false
            fields["message"] = .string(Labels.pick("回执不完整，请核对结果", english: "The reply is incomplete. Please check."))
        }
        pending = .object(fields)
    }

    /// 继续发送 may go: the computer has no submission (can_submit), or one that failed before it was sent.
    public var retryable: Bool {
        pending["can_submit"].bool() || state == "failed" && pending["not_submitted"].bool() && pending["can_retry"].bool(or: true)
    }
}

/// A conversation's page before it exists (web preview id new:…).
public func isNewPage(_ chat: String?) -> Bool {
    chat?.hasPrefix("new:") == true
}

/// The first message's words in one line, at most [limit] characters.
public func oneLine(_ text: String, limit: Int) -> String {
    String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
}

/// A conversation's unsent words as the list shows them after a red [草稿] (WeChat): one line, at most 100
/// characters; empty when there is nothing but spaces.
public func draftPreview(_ text: String) -> String {
    oneLine(text, limit: 100)
}

/// Where a job stands, in the web's words (stateText).
public func newJobState(_ job: NewJob) -> String {
    switch job.state {
    case "accepted": return "新对话已就绪"
    case "failed": return "没发出去"
    case "unconfirmed": return job.createdID.isEmpty ? "尚未确认发送" : Labels.pick("首发设置尚未确认", english: "Settings not confirmed")
    case "dispatching": return "发送中…"
    default: return "对话创建中…"
    }
}

/// The second line of its row, and the one under the first message on its page: where it stands, or what is wrong.
public func newJobInline(_ job: NewJob, catalog: AgentCatalogSnapshot = .current) -> String {
    if let trouble = job.trouble(catalog: catalog) { return trouble.title }
    return job.note.isEmpty ? (job.state == "accepted" ? "" : newJobState(job)) : job.note
}

/// A row above the list for a job not on screen (web dockText).
public func newJobDock(_ job: NewJob, catalog: AgentCatalogSnapshot = .current) -> String {
    let words = oneLine(job.text, limit: 60)
    return Labels.sourceName(job.app, catalog: catalog) + " · " + newJobState(job) + " · " + (words.isEmpty ? "新对话" : words)
}
