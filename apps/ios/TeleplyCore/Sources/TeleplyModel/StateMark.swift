import Foundation

/// How a conversation stands (Android HomeLook.kt). One sign says it, the same on every page, and no words stand beside it.
public enum StateMark: Sendable, Equatable {
    case waiting, running, stopping, checking, failed, stopped, unread, done

    /// Only for a screen reader.
    public var words: String {
        switch self {
        case .waiting: return Labels.pick("等你回答", english: "Waiting for you")
        case .running: return Labels.pick("正在做", english: "Working")
        case .stopping: return Labels.pick("正在停下", english: "Stopping")
        case .checking: return Labels.pick("待核实", english: "Status unconfirmed")
        case .failed: return Labels.pick("没做成", english: "Failed")
        case .stopped: return Labels.pick("已停止", english: "Stopped")
        case .unread: return Labels.pick("做完了，还没看", english: "Done, not read yet")
        case .done: return Labels.pick("做完了", english: "Done")
        }
    }

    /// Of one conversation in the window at the right, where a quiet one is done. [status]: its own word for it, while the
    /// computer keeps no record of it.
    public init(_ status: String, _ record: DeskRecord?, down: Bool) {
        let state = record?.state ?? status
        if record?.unverified == true || record?.stopUnconfirmed == true || down && ["running", "waiting"].contains(state) {
            self = .checking
        } else if record?.stopping == true {
            self = .stopping
        } else {
            switch state {
            case "waiting": self = .waiting
            case "running": self = .running
            case "failed": self = .failed
            case "stopped": self = .stopped
            default: self = .done
            }
        }
    }
}

extension HomeTopic {
    /// Nil while nothing goes on in it, whether it was read or not.
    public var mark: StateMark? {
        switch status {
        case .waiting: return .waiting
        case .checking: return .checking
        case .running: return record?.stopping == true ? .stopping : .running
        case .quiet: return nil
        }
    }
}

extension DeskRecord {
    /// How far its plan is, 0 … 1; nil when there is nothing to count.
    public var part: Double? {
        guard let count = plan?.count, count.total > 0 else { return nil }
        return min(1, max(0, Double(count.done) / Double(count.total)))
    }
}
