import SwiftUI
import TeleplyModel

/// Where a conversation's model and context come from (Android runtimeOf): Claude's from the desktop (the state's
/// runtime), the others from the session record (the page's runtime), with the state's as a fallback. 0.6.6: DeepSeek's
/// state carries its context, read every 2.5 s (its live stream gets the numbers only once), so that one leads.
func runtimeOf(app: String, control: JSONValue, page: JSONValue) -> JSONValue {
    let fromControl = control["runtime"]
    if app == "claude", fromControl.isObject { return fromControl }
    if app == "deepseek", fromControl["context_state"].string() == "available" { return fromControl }
    return page.isObject && !page.object.isEmpty ? page : fromControl
}

/// The context percentage the ring shows; nil while there is none.
func contextPercent(_ runtime: JSONValue) -> Int? {
    guard runtime["context_state"].string() == "available", runtime.has("percent") else { return nil }
    return min(100, max(0, Int(runtime["percent"].double().rounded())))
}

/// Reusable context usage progress ring visual shared by the title bar (`ContextRing`) and the Codex compact row.
struct ContextRingGlyph: View {
    let percent: Int?
    var compacting = false
    var size: CGFloat = 26

    var body: some View {
        let warn = (percent ?? 0) >= 80
        let strokeColor: Color = compacting ? Palette.accent : warn ? Palette.warning : Palette.muted
        let fraction: CGFloat = compacting ? 0.72 : CGFloat(percent ?? 0) / 100
        ZStack {
            Circle().stroke(Palette.line, lineWidth: 3)
            if percent != nil || compacting {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if compacting {
                Image(systemName: "arrow.2.circlepath")
                    .font(.system(size: max(9, size * 0.36), weight: .semibold))
                    .foregroundStyle(Palette.accent)
            } else if let percent {
                Text(verbatim: "\(percent)")
                    .font(.system(size: max(9, size * 0.34), weight: .semibold))
                    .foregroundStyle(warn ? Palette.warning : Palette.muted)
            } else {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: max(9, size * 0.36), weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Context usage ring (web .ctx-ring; spec 4.3): 26 pt, 3 pt stroke, the percentage inside at 9 pt (it does not
/// grow with the text size, so the large content viewer shows it); amber from 80%.
struct ContextRing: View {
    let percent: Int
    var compacting = false
    var size: CGFloat = 26
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ContextRingGlyph(percent: percent, compacting: compacting, size: size)
                .frame(width: size > 26 ? 44 : 36, height: size > 26 ? 44 : 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("上下文已用约 \(percent)%，查看会话状态"))
        .accessibilityShowsLargeContentViewer {
            Label {
                Text("上下文 \(percent)%")
            } icon: {
                Image(systemName: "gauge.with.dots.needle.33percent")
            }
        }
    }
}

/// 会话状态 (spec 4.3): from the ring as a popover. Context first, as one big number with a bar and the token
/// counts; then model and effort as two tiles; then one line on where the numbers come from and how fresh they are.
struct RuntimePanel: View {
    let app: String
    let control: JSONValue
    let runtime: JSONValue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if runtime.object.isEmpty {
                Text("这个会话还没有可显示的状态。")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .padding(18)
            } else {
                content
            }
        }
        .frame(width: 300, alignment: .leading)
    }

    private var content: some View {
        let state = runtime["context_state"].string()
        let percent = contextPercent(runtime)
        let ink = (percent ?? 0) >= 80 ? Palette.warning : Palette.ink
        let used = runtime["used_tokens"].int64()
        let window = runtime["context_window"].int64()
        // Without the window only the last request's size is known (web: 最近输入 N tokens).
        let counts = used > 0 && window > 0 ? LF("已用%@ · 窗口%@", Labels.wan(used), Labels.wan(window))
            : used > 0 && state == "partial" ? LF("最近输入 %@ tokens · 窗口大小未知", Labels.wan(used)) : nil
        let effort = effortShown
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline, spacing: 0) {
                    if let percent {
                        Text(verbatim: "\(percent)")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(ink)
                        Text(verbatim: "%")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.leading, 1)
                    } else {
                        Text(L(contextText(state)))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                    }
                    Text("上下文")
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .padding(.leading, 8)
                }
                if let percent {
                    ProgressView(value: Double(percent), total: 100)
                        .progressViewStyle(.linear)
                        .tint(percent >= 80 ? Palette.warning : Palette.accent)
                        .padding(.top, 10)
                }
                if let counts {
                    Text(counts)
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 8)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(contextAccessibility(percent: percent, state: state, counts: counts)))
            HStack(spacing: 8) {
                tile("模型", modelLabel(runtime["model"].string()), nil)
                tile("推理强度", effort.isEmpty ? L("暂无") : Labels.effort(effort),
                     Labels.effort(effort).lowercased() != effort.lowercased() ? effort : nil)
            }
            .padding(.top, 14)
            Text(footer(percent: percent))
                .captionFont()
                .foregroundStyle(Palette.muted)
                .padding(.top, 12)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    /// What the ring and the counts say, read as one sentence: "About 42% of context used, Used 16.9K, Window 200K".
    private func contextAccessibility(percent: Int?, state: String, counts: String?) -> String {
        var words = percent.map { LF("上下文已用约 %lld%%", $0) } ?? L("上下文") + L(contextText(state))
        if let counts {
            words += LF("，%@", counts.replacingOccurrences(of: " · ", with: "，"))
        }
        return words
    }

    private func tile(_ label: String, _ value: String, _ original: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L(label))
                .captionFont()
                .foregroundStyle(Palette.muted)
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(value)
                    .scaledFont(15, .semibold, relativeTo: .callout)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                if let original {
                    Text(original)
                        .scaledFont(11, .medium, relativeTo: .caption2)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func contextText(_ state: String) -> String {
        switch state {
        case "waiting": return "等待更新"
        case "partial": return "数据不全"
        default: return "暂无数据"
        }
    }

    /// The effort the record names; for Claude, when it names none, what the desktop shows or keeps as its setting
    /// (10-26: the context label was not read, and the effort went with it while the chip showed High).
    private var effortShown: String {
        let recorded = runtime["effort"].string()
        guard recorded.isEmpty, app == "claude" else { return recorded }
        let shown = control["effort_label"].string()
        return shown.isEmpty ? control["settings"]["effort"].string() : shown
    }

    /// The model's display name: Claude's desktop label, Codex's catalog name, otherwise the id.
    private func modelLabel(_ id: String) -> String {
        if app == "claude", !control["model_label"].string().isEmpty { return control["model_label"].string() }
        let named = control["catalog"]["models"].array.first { $0["id"].string() == id }?["name"].string() ?? ""
        if !named.isEmpty { return named }
        return id.isEmpty ? L("暂无") : id
    }

    private func footer(percent: Int?) -> String {
        let seconds = max(runtime["model_time"].int64(), runtime["usage_time"].int64())
        let ago = seconds > 0 ? Labels.ago(seconds > 10_000_000_000 ? seconds : seconds * 1000) : ""
        let joined = ago == "刚刚" || ago.hasSuffix("前")
        let fresh = Labels.pick(ago + (joined ? "更新" : " 更新"), english: "Updated " + ago.prefix(1).lowercased() + String(ago.dropFirst()))
        return [L(app == "claude" ? "来自电脑上的 Claude" : "来自会话记录"), ago.isEmpty ? nil : fresh, percent != nil ? L("比例是估算值") : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
