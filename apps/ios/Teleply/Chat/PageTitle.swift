import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

struct PageTitle: View {
    private struct Shown {
        let item: DeskItem?
        let row: DeskRow?
        let record: DeskRecord?
    }
    @Environment(HoldStage.self) private var stage: HoldStage?
    @State private var stood = Stood<String?, Shown>()
    let model: AppModel
    let dark: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.phoneScheme) private var phoneScheme
    @State private var showing = false

    var body: some View {
        let open = model.openItem
        let shown = stood.shown(Shown(item: open, row: open.flatMap { model.row(of: $0.key) }, record: model.openRecord), of: open?.key,
                                still: stage?.busy == true || model.screen != .reading)
        let item = shown.item, row = shown.row, rec = shown.record
        let names: [String] = [row?.name ?? "", rec?.thing ?? "", model.chat?.title ?? "", item?.title ?? ""]
        let name: String = names.first { !$0.isEmpty } ?? L("对话")
        let matter: String = [rec?.matter ?? "", item?.matter ?? ""].first { !$0.isEmpty } ?? ""
        let label = title(item, row, rec, name, matter)
            .environment(\.colorScheme, dark ? .dark : scheme)
        if let row, row.count > 1 {
            Button { showing = true } label: { label }
                .buttonStyle(PressScaleStyle())
                .accessibilityIdentifier("page.title")
                .popover(isPresented: $showing) {
                    TitleConversations(model: model, row: row, showing: $showing)
                        .id(row.id)
                        .presentationBackground(Look.float)
                        .presentationCompactAdaptation(.popover)
                }
                .phoneLook(phoneScheme)
        } else {
            label.accessibilityIdentifier("page.title")
        }
    }

    private func title(_ item: DeskItem?, _ row: DeskRow?, _ rec: DeskRecord?, _ name: String, _ matter: String) -> some View {
        HStack(spacing: 8) {
            mark(item, row, rec, name)
                .frame(width: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(verbatim: name)
                        .scaledFont(19, .semibold, relativeTo: .headline)
                        .foregroundStyle(Look.ink)
                    if let row, row.count > 1 {
                        Image(systemName: "chevron.down")
                            .scaledFont(13, .semibold, relativeTo: .caption)
                            .foregroundStyle(Look.dim)
                    }
                }
                if !matter.isEmpty, matter != name {
                    Text(verbatim: matter)
                        .scaledFont(13, relativeTo: .caption)
                        .foregroundStyle(Palette.muted)
                        // Its own width is ideal: the title bar makes room for the wider of the two lines.
                        .minimumScaleFactor(1)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxHeight: 44)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func mark(_ item: DeskItem?, _ row: DeskRow?, _ rec: DeskRecord?, _ name: String) -> some View {
        let app: String = item?.app ?? rec?.app ?? model.app
        if rec?.state == "waiting" {
            AgentDisc(app: app, size: 36, ring: .ask, onBlack: rec?.works == true)
        } else if rec?.works ?? model.conversation.control.running {
            AgentDisc(app: app, size: 36, ring: progress(rec), onBlack: true)
        } else {
            PaperView(face: face(item, row, rec, name), name: name, app: app, size: .title,
                      picture: { key, n in await model.desk.picture(key, n) })
        }
    }

    private func progress(_ rec: DeskRecord?) -> AgentDisc.Ring {
        guard let plan = rec?.plan, plan.total > 0 else { return .turning }
        let part: Double = min(0.96, max(0.03, (Double(plan.done) + 0.4) / Double(plan.total)))
        return .part(part)
    }

    private func face(_ item: DeskItem?, _ row: DeskRow?, _ rec: DeskRecord?, _ name: String) -> PaperFace {
        if let row, let thing = model.home.things.first(where: { $0.row.id == row.id }) {
            return model.face(of: thing)
        }
        guard let item else { return .letter(paperLetter(name)) }
        return paperFace(name: name, item: item, record: rec, kept: nil)
    }
}

private struct TitleConversations: View {
    let model: AppModel
    let row: DeskRow
    @Binding var showing: Bool
    @State private var all: [DeskItem]?
    @State private var tall: CGFloat?
    @State private var changed = Date.distantPast

    var body: some View {
        let entries: [ThingEntry] = thingEntries(row, all ?? row.items, hidden: model.hidden)
        let here: String? = model.openItem?.key
        let height: CGFloat = CGFloat(entries.count) * 44 + 16
        ScrollView {
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    ThingLine(model: model, entry: entry, here: entry.item.key == here, holds: false) {
                        guard Date().timeIntervalSince(changed) > DeskAnswers.deaf else { return }
                        showing = false
                        model.open(entry.item)
                    }
                }
            }
            .padding(8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        }
        .frame(width: 300, height: min(tall ?? height, limit))
        .scrollBounceBehavior(.basedOnSize)
        .task(id: row.id) {
            let items: [DeskItem] = await model.conversations(of: row)
            guard !Task.isCancelled else { return }
            if thingEntries(row, items, hidden: model.hidden).count != entries.count { changed = Date() }
            all = items
        }
    }

    private var limit: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow
        return (window?.bounds.height ?? 640) * 0.6
    }
}
