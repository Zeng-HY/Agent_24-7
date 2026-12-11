import Foundation

public let sideChatQuoteLimit = 4000

public func sideChatQuote(_ text: String, limit: Int = sideChatQuoteLimit) -> String {
    text.count > limit ? String(text.prefix(max(0, limit))) + "…" : text
}

public func newSideChatRequestID() -> String {
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
}

public func isValidSideChatRequestID(_ value: String) -> Bool {
    value.utf8.count == 32 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
}

public struct SideChatSubmissionKey: Sendable, Equatable {
    public var app: String
    public var text: String
    public var quote: String

    public init(app: String, text: String, quote: String) {
        self.app = app
        self.text = text
        self.quote = quote
    }
}

public struct SideChatDraftState: Sendable, Equatable {
    public var app: String
    public var text: String
    public var quote: String
    public var requestID = ""
    public var lastSubmitted: SideChatSubmissionKey?
    public var locked = false

    public init(app: String, text: String = "", quote: String = "") {
        self.app = app
        self.text = text
        self.quote = quote
    }

    public mutating func prepareRequestID(generator: () -> String = newSideChatRequestID) -> String {
        let key = SideChatSubmissionKey(app: app, text: text, quote: quote)
        if requestID.isEmpty || lastSubmitted != key {
            requestID = generator()
            lastSubmitted = key
        }
        return requestID
    }

    public mutating func noteBadRequest() {
        requestID = ""
        lastSubmitted = nil
        locked = false
    }

    public mutating func noteUncertain() { locked = true }
    public mutating func noteUnsupported() { noteBadRequest() }
}

public func sideChatRequestBody(parent: Chat?, parentCwd: String, app: String, text: String,
                                quote: String, requestID: String) -> JSONValue {
    let parentObject: JSONValue = [
        "app": .string(parent?.app ?? ""), "id": .string(parent?.id ?? ""),
        "title": .string(parent?.title ?? ""), "cwd": .string(parentCwd), "folder": .string(parent?.folder ?? "")
    ]
    return ["parent": parentObject, "app": .string(app), "mode": "side_chat", "text": .string(text),
            "quote": .string(quote), "settings": [:], "request_id": .string(requestID)]
}

public enum SideChatFailureKind: Sendable, Equatable {
    case inProgress, noReply, badRequest, unsupported
}

public struct SideChatFailure: Error, UserFacingError, Sendable, Equatable {
    public let kind: SideChatFailureKind
    public let message: String

    public init(kind: SideChatFailureKind, message: String) {
        self.kind = kind
        self.message = message
    }

    public static func classify(_ error: any Error) -> SideChatFailure {
        if let failure = error as? ServiceFailure {
            switch failure.status {
            case 504:
                return Self(kind: .inProgress, message: "电脑还在创建，稍后点「再试一次」查看结果（不会重复建）")
            case 404:
                return Self(kind: .unsupported, message: "这台电脑的遥应版本还不支持开侧边对话，请先更新电脑端")
            case 400:
                let detail = failure.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                return Self(kind: .badRequest, message: detail.isEmpty ? "没建成，请改一下再试" : detail)
            default:
                break
            }
        }
        return Self(kind: .noReply, message: "没收到电脑的回复。点「再试一次」，不会重复建。")
    }
}
