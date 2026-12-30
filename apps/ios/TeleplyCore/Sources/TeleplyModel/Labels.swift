import Foundation

/// The words the pages show for sources, states, times and counts, as the web and Android write them.
public enum Labels {
    /// Set once at launch from the iPhone language; tests keep Chinese.
    nonisolated(unsafe) public static var language = "zh-Hans"
    static var english: Bool { language.hasPrefix("en") }

    /// The words in the phone's language.
    public static func pick(_ chinese: String, english words: String) -> String { english ? words : chinese }

    /// An assistant's name: the catalog's, in the phone's language; the id for one the catalog does not know yet.
    /// The three old ones keep their names exactly as before (they are in the built-in catalog).
    public static func sourceName(_ app: String, catalog: AgentCatalogSnapshot = .current) -> String {
        catalog.name(app)
    }

    /// A list row's state (Android statusLabel).
    public static func status(_ status: String) -> String {
        switch status {
        case "running": return english ? "● Running" : "● 运行中"
        case "waiting": return english ? "Waiting for you" : "等待你处理"
        case "idle": return english ? "Idle" : "空闲"
        case "stopped": return english ? "Stopped" : "已停止"
        case "failed": return english ? "Failed" : "失败"
        default: return english ? "Unknown" : "状态不明"
        }
    }

    /// Web ago(): 刚刚, N 分钟前, 今天 HH:MM, 昨天 HH:MM, M-D HH:MM; nothing for no time.
    public static func ago(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard milliseconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return english ? "Just now" : "刚刚" }
        if seconds < 3_600 { return english ? "\(seconds / 60) min ago" : "\(seconds / 60) 分钟前" }
        let parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let hhmm = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return (english ? "Today " : "今天 ") + hhmm }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return (english ? "Yesterday " : "昨天 ") + hhmm }
        return "\(parts.month ?? 0)-\(parts.day ?? 0) \(hhmm)"
    }

    /// Token counts: 16.9万 from ten thousand on, one decimal, no ".0" (Android wan). English counts in thousands and millions.
    public static func wan(_ value: Int64) -> String { wan(value, english: english) }

    static func wan(_ value: Int64, english: Bool) -> String {
        guard value >= (english ? 1_000 : 10_000) else { return String(value) }
        let (unit, sign) = !english ? (10_000.0, "万") : value < 999_950 ? (1_000.0, "K") : (1_000_000.0, "M")
        let text = String(format: "%.1f", Double(value) / unit)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + sign
    }

    /// How deep it thinks, as 会话状态 shows it: the same words as on the model's chip.
    public static func effort(_ value: String) -> String {
        let id = value.lowercased(), name = effortName(id)
        return name == id ? value : name
    }
}
