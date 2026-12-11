import SwiftUI
import TeleplyIsland
import TeleplyModel

/// A row's state colour (Android ChatRow): running green, waiting orange, failed red, unknown amber.
func statusColor(_ status: String) -> Color {
    switch status {
    case "running": return Palette.success
    case "waiting": return Palette.askGo
    case "failed": return Palette.danger
    case "unknown", "": return Palette.warning
    default: return Palette.muted
    }
}

/// Web .conv row (static/reading-ui.js; Android ChatRow): source badge, title, time; state and folder; one line
/// of preview. A group row (未分组的会话) says how many sessions it holds and folds them ([open]); a child found
/// by search says whose it is. Words left unsent in the conversation's box show instead of the preview, after a red
/// [草稿] (WeChat; user 10-26).
struct ChatRow: View {
    let chat: Chat
    var first = false
    var open: Bool?
    var draft: String?
    /// The catalog of the computer in use: a new assistant's name comes from it (handoff 3.3).
    var catalog: AgentCatalogSnapshot = .current

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest text sizes the parts take their own lines instead of cutting the title (spec 2.3).
        let large = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 0) {
            if !first {
                Rectangle()
                    .fill(scheme == .dark ? Palette.line : Palette.panel)
                    .frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 6) {
                if large {
                    if !chat.app.isEmpty { SourceBadge(app: chat.app, catalog: catalog) }
                    title.lineLimit(3)
                    if chat.updated > 0 { RowTime(updated: chat.updated) }
                } else {
                    HStack(spacing: 8) {
                        if !chat.app.isEmpty { SourceBadge(app: chat.app, catalog: catalog) }
                        title
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if chat.updated > 0 { RowTime(updated: chat.updated) }
                    }
                }
                let state = stateView
                if large {
                    state
                    if !detail.isEmpty {
                        Text(detailBody)
                            .noteFont()
                            .foregroundStyle(Palette.muted)
                            .lineLimit(3)
                    }
                } else {
                    HStack(spacing: 0) {
                        state
                            .lineLimit(1)
                            .fixedSize()
                        if !detail.isEmpty {
                            Text(detail)
                                .noteFont()
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                        }
                    }
                }
                if let draft {
                    Text("\(Text("[草稿]").foregroundStyle(Palette.danger)) \(draft)")
                        .smallBodyFont()
                        .foregroundStyle(Palette.muted)
                        .lineLimit(large ? 2 : 1)
                        .accessibilityLabel(Text(LF("草稿：%@", draft)))
                } else if !chat.preview.isEmpty {
                    Text(chat.preview)
                        .smallBodyFont()
                        .foregroundStyle(Palette.muted)
                        .lineLimit(large ? 2 : 1)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 14)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(L(open.map { $0 ? "已展开" : "已收起" } ?? "")))
    }

    private var title: some View {
        Text(chat.title + (open.map { $0 ? " ▾" : " ▸" } ?? ""))
            .bodyFont(.semibold)
            .foregroundStyle(Palette.ink)
    }

    /// 0.6.4: a running row ticks by itself, from the computer's turn start: "运行中 · 3 分 12 秒".
    @ViewBuilder private var stateView: some View {
        if chat.status == "running" && chat.turnStarted > 0 {
            RunningStatus(started: Int(chat.turnStarted)).guideTip(.timer)
        } else {
            Text(Labels.status(chat.status))
                .noteFont(chat.status == "running" || chat.status == "waiting" ? .semibold : .regular)
                .foregroundStyle(statusColor(chat.status))
        }
    }

    private var detail: String {
        var text: String
        if chat.group {
            text = LF(" · %lld 个", chat.childCount)
                + (chat.childRunning > 0 ? LF("，%lld 个运行中", chat.childRunning) : "")
        } else if let label = chat.branchLabel {
            text = " · " + L(label)
        } else if chat.kind == "subagent" {
            text = L(" · 子智能体")
        } else if chat.kind == "delegated" {
            text = L(" · 跨助手任务")
        } else if !chat.folder.isEmpty {
            text = " · " + chat.folder
        } else {
            text = ""
        }
        if !chat.delegatedFromTitle.isEmpty {
            text += LF(" · 由「%@」指挥", chat.delegatedFromTitle)
        } else if !chat.kind.isEmpty {
            text += chat.parentTitle.isEmpty ? L(" · 未分组") : LF(" · 属于「%@」", chat.parentTitle)
        }
        return text
    }

    /// The same line without its leading " · ", for the large text sizes that draw it under the title.
    private var detailBody: String {
        detail.hasPrefix(" · ") ? String(detail.dropFirst(3)) : detail
    }
}

/// A row's time, worked out again every minute. 11-02: a row whose values have not changed is not drawn again, so a
/// row read at 12:23 still said 刚刚 at 13:23 (the web list is rebuilt once a minute for the same reason).
struct RowTime: View {
    let updated: Int64

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(Labels.ago(updated, now: context.date))
                .captionFont()
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
    }
}

/// 0.6.4: the list row's running line, ticking by itself from the computer's turn start. Its width is pinned so a
/// longer reading cannot push the preview or the time of day around.
struct RunningStatus: View {
    let started: Int

    var body: some View {
        TimelineView(.periodic(from: Date.now, by: 1)) { context in
            Text(IslandWords.runningLine(started: started, now: Int(context.date.timeIntervalSince1970)))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.success)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: Labels.language.hasPrefix("en") ? 156 : 112, alignment: .leading)
        }
        .accessibilityLabel(Text("运行中"))
    }
}

/// 子对话 N 个 · M 个运行中, or 收起子对话 (web .conv-fold): folds a row's children under it.
struct FoldRow: View {
    let depth: Int
    let open: Bool
    let count: Int
    let running: Int
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text((open ? "▾ " + L("收起子对话") : "▸ " + L("子对话") + " \(count) " + L("个"))
                 + (running > 0 ? " · \(running) " + L("个运行中") : ""))
                .noteFont(.medium)
                .foregroundStyle(Palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16 + CGFloat(depth - 1) * 12)
                .padding(.top, 2)
                .padding(.bottom, 12)
        }
        .buttonStyle(RowPressStyle())
        .accessibilityValue(Text(L(open ? "已展开" : "已收起")))
    }
}

/// A child under its conversation (web .conv-child): a line on the left, its title, state and time.
struct ChildRow: View {
    let chat: Chat
    let parent: Chat
    let depth: Int
    let catalog: AgentCatalogSnapshot

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Palette.line.opacity(1 - Double(depth - 1) * 0.18))
                .frame(width: 2)
                .padding(.leading, 11 + CGFloat(depth - 1) * 12)
                .padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if chat.app != parent.app { SourceBadge(app: chat.app, catalog: catalog) }
                    Text(chat.title)
                        .scaledFont(15, .medium, relativeTo: .callout)
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if chat.updated > 0 { RowTime(updated: chat.updated) }
                }
                HStack(spacing: 0) {
                    Text(Labels.status(chat.status))
                        .captionFont()
                        .foregroundStyle(chat.status == "unknown" || chat.status.isEmpty ? Palette.muted : statusColor(chat.status))
                    if let label = chat.branchLabel { Text(" · " + L(label)).captionFont() }
                    if chat.kind == "subagent" || chat.kind == "delegated" {
                        Text(L(chat.kind == "subagent" ? " · 子智能体" : " · 跨助手任务"))
                            .captionFont()
                            .foregroundStyle(Palette.muted)
                    }
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 4)
            .padding(.vertical, 9)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MissingConsoleRow: View {
    let title: String
    let app: String
    var first = false
    var catalog: AgentCatalogSnapshot = .current
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !first {
                Rectangle().fill(scheme == .dark ? Palette.line : Palette.panel).frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if !app.isEmpty { SourceBadge(app: app, catalog: catalog).opacity(0.45) }
                    Text(title).bodyFont(.semibold).foregroundStyle(Palette.muted).lineLimit(1)
                }
                Text("找不到了").noteFont().foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
