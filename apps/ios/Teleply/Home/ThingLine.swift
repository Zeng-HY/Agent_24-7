import SwiftUI
import TeleplyModel
import TeleplyState

/// One conversation of a thing in one line: whose it is, what it is about, when (design.md §3.4). Under an unfolded row of the
/// first page, and in the panel behind the title of a conversation.
struct ThingLine: View {
    let model: AppModel
    let entry: ThingEntry
    /// The conversation on the screen.
    var here = false
    /// It can be held to speak; not in a sheet or a popover, which stands above the layer that draws a hold.
    var holds = true
    let open: () -> Void

    @Environment(HoldStage.self) private var stage: HoldStage?
    @State private var naming = false
    @State private var title = ""

    private var item: DeskItem { entry.item }
    private var name: String { item.matter.isEmpty ? item.title : item.matter }

    var body: some View {
        let status = DeskWords.kind(model.desk.record(item.key))
        let button = Button(action: stage?.tap(open) ?? open) { label(status) }
            .buttonStyle(PressScaleStyle())
            .accessibilityAddTraits(here ? .isSelected : [])
            .accessibilityIdentifier("home.line." + item.key)
        if holds {
            button
                .holdToSay { _ in target }
                .alert("改名", isPresented: $naming) {
                    TextField("名字", text: $title)
                    Button("好") {
                        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { model.renameChat(model.chat(of: item), title: trimmed) }
                    }
                    Button("取消", role: .cancel) {}
                }
        } else {
            button
        }
    }

    private func label(_ status: DeskWords.Kind) -> some View {
        HStack(spacing: 8) {
            if status == .running {
                DeskRing(size: 18, color: Palette.tint(item.app))
                    .accessibilityLabel(Text("正在做"))
            } else {
                SourceMark(app: item.app, size: 18)
            }
            if status == .new {
                Circle().fill(Look.fresh).frame(width: 8, height: 8)
                    .accessibilityLabel(Text("做完了，还没看"))
            }
            Text(verbatim: name)
                .scaledFont(16, status == .new ? .semibold : .regular)
                .foregroundStyle(Look.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            tail(status).layoutPriority(1)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.leading, entry.depth == 1 ? 16 : 0)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func tail(_ status: DeskWords.Kind) -> some View {
        if here {
            Image(systemName: "checkmark")
                .scaledFont(14)
                .foregroundStyle(Look.ink)
                .accessibilityHidden(true)
        } else if status == .waiting {
            Text("等你定").scaledFont(13, relativeTo: .footnote).foregroundStyle(Look.askInk)
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = Int64(context.date.timeIntervalSince1970 * 1_000) + model.desk.book.offset
                Text(verbatim: DeskWords.clock(item.at, now: now))
                    .scaledFont(13, relativeTo: .footnote)
                    .monospacedDigit()
                    .foregroundStyle(Look.dim)
            }
        }
    }

    private var target: HoldTarget {
        let chat = model.chat(of: item)
        var actions: [HoldAction] = []
        if !chat.group, chat.kind.isEmpty, model.catalog.can(chat.app, { $0.rename }) {
            actions.append(HoldAction(id: "rename", title: L("改名"), symbol: "pencil") {
                title = chat.title
                naming = true
            })
        }
        if !chat.group, chat.kind.isEmpty, chat.status != "running", model.catalog.can(chat.app, { $0.archive }) {
            actions.append(HoldAction(id: "archive", title: L("归档"), symbol: "archivebox", danger: true) {
                model.archive(chat)
            })
        }
        return HoldTarget(id: "line|" + item.key, what: .chat(item, quote: ""), name: name, actions: actions, radius: 12)
    }
}
