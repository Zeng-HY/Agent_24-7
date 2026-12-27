import Foundation

/// One question or approval waiting in a conversation, for the question bar above the input card (Android
/// PendingCard): [kind] is question, choice, actions or approval; [progress] Claude's "1/3"; [count] how many
/// DeepSeek items wait.
public struct PendingCard: Equatable, Sendable {
    public var kind: String
    public var summary: String
    public var progress: String
    public var count: Int

    public init(kind: String, summary: String, progress: String = "", count: Int = 1) {
        self.kind = kind
        self.summary = summary
        self.progress = progress
        self.count = count
    }
}

/// Antigravity's transcript and interactive state travel separately. Only the
/// state can supply a card to answer. A tool row is a reason to read it again.
public func antigravityQuestionSignal(app: String, message: Message?) -> Bool {
    guard app == "antigravity", let message, message.status != "failed" else { return false }
    if message.role == "assistant" { return message.kind == "question" }
    guard message.role == "tool" else { return false }
    let name = message.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return name == "ask_question" || name == "ask question"
}

/// What waits for an answer in a source's state (Android pendingCards): Codex's pending question cards; Claude's
/// desktop prompt, or else its plan options; DeepSeek's approvals first, then its questions; a new assistant's own
/// cards (docs §五, handoff 3.4). [catalog] is the caller's copy of the computer's assistants (handoff 第三段).
public func pendingCards(app: String, raw: JSONValue, catalog: AgentCatalogSnapshot) -> [PendingCard] {
    guard catalog.isLegacy(app) else {
        let cards = genericCards(raw)
        guard let first = cards.first else { return [] }
        let names = catalog.name(app)
        let approval = first["kind"].string() == "approval"
        if app == "antigravity", !approval, let question = first["questions"].array.first,
           !question["isSecret"].bool() {
            let text = question["question"].string().trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return [PendingCard(kind: "question", summary: text, count: cards.count)] }
        }
        return [PendingCard(kind: approval ? "approval" : "question",
                            summary: genericCardTitle(first, app: app, assistant: names, catalog: catalog),
                            count: cards.count)]
    }
    switch app {
    case "claude":
        let prompt = raw["prompt"]
        if claudeAsks(raw) { return [PendingCard(kind: "choice", summary: prompt["title"].string(), progress: prompt["progress"].string())] }
        return raw["actions"].array.isEmpty ? [] : [PendingCard(kind: "actions", summary: "计划与执行选项")]
    case "deepseek":
        let approvals = deepseekApprovals(raw)
        let questions = deepseekQuestionCards(raw)
        let total = approvals.count + questions.count
        if total == 0 { return [] }
        if let first = approvals.first {
            let tool = first["request"]["toolName"].string()
            return [PendingCard(kind: "approval", summary: (Labels.english ? "Approve This Step?" : "批准这一步吗？") + (tool.isEmpty ? "" : " · " + tool), count: total)]
        }
        let question = questions.first?["questions"].array.first?["question"].string() ?? ""
        return [PendingCard(kind: "question", summary: question.isEmpty ? (Labels.english ? "Question to Answer" : "有问题要回答") : question, count: total)]
    default:
        return raw["questions"].array.filter { $0["status"].string() == "pending" }.map { card in
            // 11-16: Codex's approval requests come as a card of their own (command or file), with two choices.
            if card["kind"].string() == "approval" {
                let file = card["approval_type"].string() == "file"
                let summary: String
                if !card["answerable"].bool() { summary = Labels.english ? "Codex Is Waiting for You on the Computer" : "Codex 在电脑上等你处理" }
                else if file { summary = "Codex 想改文件" }
                else { summary = "Codex 想运行命令" }
                return PendingCard(kind: "approval", summary: summary)
            }
            let question = card["questions"].array.first?["question"].string() ?? ""
            return PendingCard(kind: "question", summary: question.isEmpty ? "Codex 有问题要问你" : question)
        }
    }
}

/// The generic cards a state still waits on (docs §五, handoff 3.4): `status` pending, an id, and at least one
/// question. Everything else in `questions` is ignored — an answered card is gone from the computer's state anyway.
public func genericCards(_ raw: JSONValue) -> [JSONValue] {
    raw["questions"].array.filter {
        $0["status"].string() == "pending" && !$0["id"].string().isEmpty && !$0["questions"].array.isEmpty
    }
}

/// A generic card's heading: its own `title`, else the first question's `header`, else "<assistant> 等你批准 /
/// 有问题要问你" (docs §五; the web's generic-ui.js titleOf).
public func genericCardTitle(_ card: JSONValue, app: String, assistant: String = "",
                             catalog: AgentCatalogSnapshot) -> String {
    let title = card["title"].string()
    if !title.isEmpty { return title }
    let header = card["questions"].array.first?["header"].string() ?? ""
    if !header.isEmpty { return header }
    let named = assistant.isEmpty ? catalog.name(app) : assistant
    if card["kind"].string() == "approval" {
        return named + (Labels.english ? " Is Waiting for Your Approval" : " 等你批准")
    }
    return named + (Labels.english ? " Has a Question for You" : " 有问题要问你")
}

/// Whether Claude's desktop shows a question laid out for the phone (web askParts): a prompt with choices or
/// navigation. Its buttons are also the plan options, so those show only without one (the PC repeated them as
/// raw names under the question until dev.23).
public func claudeAsks(_ raw: JSONValue) -> Bool {
    let prompt = raw["prompt"]
    return prompt.isObject && (!prompt["choices"].array.isEmpty || !prompt["nav"].array.isEmpty)
}

/// An option's words on Claude's question card. Since Windows dev.24 a ticked option of a question that takes several
/// says "✓ " in its label, for the apps that did not show `pressed` (iOS 0.5.1); shown chosen here, it goes without.
public func claudeChoiceLabel(_ choice: JSONValue) -> String {
    let label = choice["label"].string()
    return choice["pressed"].bool() && label.hasPrefix("✓ ") ? String(label.dropFirst(2)) : label
}

/// Whether Claude's question also takes an answer of one's own, written on the computer (web `p.other`): the PC sends
/// its Other button as a part of its own, or null.
public func claudeTakesOther(_ prompt: JSONValue) -> Bool {
    prompt["other"].isObject || prompt["other"].bool()
}

/// DeepSeek's approval requests, each its own card.
public func deepseekApprovals(_ raw: JSONValue) -> [JSONValue] {
    raw["interactions"].array.filter { $0["event"].string() == "approval/request" }
}

/// DeepSeek's question cards: those in its state and those that came as events, once per call id.
public func deepseekQuestionCards(_ raw: JSONValue) -> [JSONValue] {
    // Filtered rather than `c ? request : nil`, whose nil is JSONValue.null and would be kept.
    let events = raw["interactions"].array.filter { $0["event"].string() == "user-questions/request" && $0["request"].isObject }.map { $0["request"] }
    var seen = Set<String>()
    return (raw["questions"].array + events).filter { seen.insert($0["callId"].string()).inserted }
}

/// Folds . and .. and the slashes, in lower case, as the web compares an HTML page's resource with the listed files
/// (artifact-preview.js).
public func normalizePath(_ path: String) -> String {
    var parts: [Substring] = []
    for bit in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: false) {
        switch bit {
        case "", ".": continue
        case "..": if !parts.isEmpty { parts.removeLast() }
        default: parts.append(bit)
        }
    }
    return parts.joined(separator: "/").lowercased()
}

/// A path written in a page that may name a file beside it (web artifact-preview relative()).
public func relativeResource(_ path: String) -> Bool {
    !path.isEmpty && !path.hasPrefix("/") && !path.hasPrefix("\\") && !path.contains(":")
        && !path.unicodeScalars.contains { $0 == "?" || $0 == "#" || $0.value < 0x20 }
}

/// The event that brought a DeepSeek question card, which its answer names.
public func deepseekQuestionEvent(_ raw: JSONValue, callId: String) -> String {
    raw["interactions"].array.first { $0["event"].string() == "user-questions/request" && $0["request"]["callId"].string() == callId }?["eventId"].string() ?? ""
}
