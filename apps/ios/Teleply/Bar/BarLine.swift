import SwiftUI
import TeleplyModel
import TeleplyState

struct BarWords {
    let text: String
    var action: String?
    var run: () -> Void = {}
    var danger = false
}

/// A hold already speaks the phone's language. A notice may have a translated prefix and an independent reason.
func barLine(_ model: AppModel, _ stage: HoldStage) -> BarWords? {
    if let note = stage.note { return BarWords(text: note.text) }
    if let row = model.justPutAway {
        return BarWords(text: L("收起来了，再有动静会回来"), action: L("撤回"), run: {
            if model.justPutAway?.id == row.id { model.putBack() }
        })
    }
    if let undo = model.undo {
        if undo.waiting { return BarWords(text: L("正在归档…")) }
        return BarWords(text: L("对话已归档"), action: L("撤销"), run: {
            if model.undo?.serial == undo.serial { model.undoArchive() }
        })
    }
    if let notice = model.notice {
        let prefix = "没改成："
        let text = notice.hasPrefix(prefix) ? L(prefix) + L(String(notice.dropFirst(prefix.count))) : L(notice)
        return BarWords(text: text, danger: notice.hasPrefix(prefix))
    }
    guard let sent = model.sayBox.sent else { return nil }
    switch sent.target {
    case .fresh, .hand:
        let name = Labels.sourceName(sent.target.app, catalog: model.catalog)
        return BarWords(text: LF("%@ 去做了", name))
    case .chat, .answer: return nil
    }
}

/// The ends of the row stay put. [line]: what this bar has to say. [minds]: it is the bar that answers now; only that one starts the clocks
/// of the notices. [tap]: what a tap on the middle does, also on a line that stands in its place.
struct BarLine<Rest: View>: View {
    let model: AppModel
    let line: BarWords?
    let minds: Bool
    let tap: () -> Void
    @ViewBuilder let rest: Rest

    var body: some View {
        let serial = minds && model.undo?.waiting == false ? model.undo?.serial : nil
        let notice = minds ? model.notice : nil
        Group {
            if let line { message(line) } else { rest }
        }
        .task(id: serial) {
            guard let serial else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { model.dropUndo(serial) }
        }
        .task(id: notice) {
            guard let notice else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, model.notice == notice { model.notice = nil }
        }
    }

    private func message(_ line: BarWords) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { labels(line) }
            VStack(alignment: .trailing, spacing: 0) { labels(line) }
        }
        .scaledFont(16)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .task(id: line.text) { AccessibilityNotification.Announcement(line.text).post() }
    }

    @ViewBuilder private func labels(_ line: BarWords) -> some View {
        Button(action: tap) {
            Text(verbatim: line.text)
                .foregroundStyle(line.danger ? Look.danger : Look.onBlack)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 60, idealWidth: 140, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .environment(\.barWords, true)
        .accessibilityIdentifier("bar.note")
        if let action = line.action {
            Button(action: line.run) {
                Text(verbatim: action)
                    .scaledFont(16, .semibold)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .id(line.text)
        }
    }
}
