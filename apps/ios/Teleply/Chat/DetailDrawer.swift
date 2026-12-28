import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// Keep the reader alive under the drawer. The page moves, its scroll position and keyboard don't get rebuilt.
struct DetailDrawer: ViewModifier {
    let model: AppModel
    @Binding var open: Bool
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(PageConfirmation.self) private var confirmation
    @Environment(\.slideInsets) private var edges
    @State private var width: CGFloat = 402
    @State private var travel: CGFloat?
    @State private var controls = CGRect.null
    @State private var closing = false

    private var span: CGFloat { min(420, max(0, width - 64)) }
    private var shift: CGFloat { still ? (open ? span : 0) : travel ?? (open ? span : 0) }

    func body(content: Content) -> some View {
        content
            .slideSurface(edges, radius: 46 * shift / max(1, span), fill: HomeInk.paper)
            .accessibilityHidden(open)
            .allowsHitTesting(!open)
            .shadow(color: .black.opacity(shift > 0 ? 0.10 : 0), radius: 24, x: 8)
            .offset(x: -shift)
            .background(alignment: .trailing) {
                if shift > 0 || open || closing {
                    ConversationDetails(model: model, controls: $controls, close: { settle(false) })
                        .frame(width: span)
                        .transition(.identity)
                        .offset(x: (span - shift) * 0.32)
                        .allowsHitTesting(open && travel == nil)
                        .accessibilityHidden(!open)
                        .accessibilityAction(.escape) { settle(false) }
                }
            }
            .slideSurface(edges, radius: 0, fill: HomeInk.under)
            .background(HomeInk.under.ignoresSafeArea(.container))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(Rectangle())
            // Keep the dismiss target in screen coordinates, outside the translated,
            // clipped and disabled conversation. The entire visible strip is tappable.
            .overlay(alignment: .leading) {
                if open && travel == nil {
                    Button { settle(false) } label: {
                        Color.clear.frame(width: max(0, width - span))
                            .frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("返回"))
                    .accessibilityIdentifier("page.details.dismiss")
                }
            }
            .gesture(DetailPan(begins: { velocity, point in
                guard !voiceOver, !stage.busy, !stage.dictating, !isNewPage(model.chat?.id) else { return false }
                return open ? velocity > 0 && !controls.contains(point) : velocity < 0
            }, change: { x in
                stage.spend()
                confirmation.clear()
                if !still { travel = min(span, max(0, (open ? span : 0) - x)) }
            }, finish: { x, speed, cancelled in
                let distance = open ? x : -x
                let quick = open ? speed > 650 : speed < -650
                settle(!cancelled && (distance > span * 0.4 || quick) ? !open : open)
            }))
            .onChange(of: open) { _, showing in if showing { dismissHomeKeyboard() } }
            .onChange(of: model.conversation.key) { travel = nil; open = false; closing = false }
            .onDisappear { travel = nil; closing = false }
    }

    private func settle(_ next: Bool) {
        // Leave the inspector mounted until the reader covers it, including a cancelled pan.
        closing = !still && !next && shift > 0
        withAnimation(still ? nil : Gilt.motion, completionCriteria: .removed) {
            open = next
            travel = nil
        } completion: {
            if !open && travel == nil { closing = false }
        }
    }
}

/// Yield before recognizing, so the directory, vertical scrolling, text selection and horizontal strips still work.
private struct DetailPan: UIGestureRecognizerRepresentable {
    let begins: (CGFloat, CGPoint) -> Bool
    let change: (CGFloat) -> Void
    let finish: (CGFloat, CGFloat, Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var starts: (CGFloat, CGPoint) -> Bool
        var origin = CGPoint.zero
        init(_ starts: @escaping (CGFloat, CGPoint) -> Bool) { self.starts = starts }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            origin = touch.location(in: nil)
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UISlider { return false }
                if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                if current === recognizer.view { break }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            return abs(speed.x) > 1.4 * abs(speed.y) && starts(speed.x, origin)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(begins) }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.starts = begins
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: nil).x
        switch recognizer.state {
        case .began, .changed: change(dx)
        case .ended: finish(dx, recognizer.velocity(in: nil).x, false)
        case .failed, .cancelled: finish(dx, 0, true)
        default: break
        }
    }
}

private struct ConversationDetails: View {
    let model: AppModel
    @Binding var controls: CGRect
    let close: () -> Void
    @State private var renaming = false
    @State private var name = ""
    @State private var showing = false

    var body: some View {
        let item = model.openItem
        let rec = model.desk.record(of: model.conversation.key)
        let row = item.flatMap { model.row(of: $0.key) }
        let title = [rec?.title, item?.title, model.chat?.title, row?.name].compactMap { $0 }.first { !$0.isEmpty } ?? L("对话")
        let chat = relatedParent(current: model.chat, listed: item.flatMap { model.chatsByKey[$0.key] }, app: model.app)
        let folder = [rec?.folder, chat?.folder, rec?.cwd].compactMap { $0 }.first { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    let source = [item?.app, rec?.app, chat?.app].compactMap { $0 }.first { !$0.isEmpty }
                    SourceMark(app: source ?? model.app, size: 20)
                    Text(verbatim: title).font(.headline).lineLimit(2).truncationMode(.middle)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                ConversationMenu(model: model)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let folder {
                        Label(folder, systemImage: "folder").textSelection(.enabled)
                    }
                    if let rec {
                        DetailControls(model: model, rec: rec, owner: model.desk.bindingID)
                            .id(rec.key)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { controls = $0 }
                        if rec.started > 0 {
                            Label(span(rec), systemImage: "clock").monospacedDigit()
                        }
                    }
                    if let chat {
                        RelatedButton(model: model, parent: chat, row: row, showing: $showing, close: close)
                    }
                    Button { model.workspace.panel("files") } label: {
                        let made = rec?.made.count ?? 0
                        Label(made > 0 ? String(made) : L("对话文件"), systemImage: "doc").frame(minHeight: 44)
                    }
                    .accessibilityLabel(Text("对话文件"))
                    if let rec, !rec.previousNames.isEmpty {
                        Label(rec.previousNames.joined(separator: "，"), systemImage: "tag").textSelection(.enabled)
                    }
                    if !model.home.asks.isEmpty || model.home.things.contains(where: { $0.fresh }) {
                        HStack(spacing: 0) { OtherDiscs(model: model, limit: 4) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .padding(.horizontal, 20)
            }
            // As wide as the drawer: the knob of the gold bar stands a little beyond the bar's end and must not be cut there.
            .padding(.horizontal, -20)
            .scrollBounceBehavior(.basedOnSize)
            if let note = model.notice {
                Text(verbatim: note).font(.footnote).foregroundStyle(.secondary)
            }
            if let row { actions(row) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page.details.open")
        .accessibilityAction(named: Text("返回对话"), close)
        .onAppear { if let item { model.desk.askChoices(item.key) } }
    }

    private func span(_ rec: DeskRecord) -> String {
        let start = Date(timeIntervalSince1970: Double(rec.started) / 1_000)
        let text = start.formatted(date: .abbreviated, time: .shortened)
        guard rec.ended > rec.started else { return text }
        let end = Date(timeIntervalSince1970: Double(rec.ended) / 1_000)
        return text + " – " + end.formatted(date: Calendar.current.isDate(start, inSameDayAs: end) ? .omitted : .abbreviated, time: .shortened)
    }

    private func actions(_ row: DeskRow) -> some View {
        let owner = model.desk.bindingID
        return HStack(spacing: 10) {
            GiltDisc(symbol: row.pinned ? "pin.fill" : "pin", label: L(row.pinned ? "取消置顶" : "置顶"), active: row.pinned, size: 50) {
                model.deskAction(owner) { await $0.pin(row.id, !row.pinned) }
            }
            GiltDisc(symbol: "pencil", label: L("改名"), size: 50) { name = row.name; renaming = true }
            Spacer(minLength: 0)
            GiltDisc(symbol: "archivebox", label: L("收起来"), size: 50) {
                guard owner == model.desk.bindingID else { return }
                model.putAway(row)
                close()
            }
        }
        .alert("改名", isPresented: $renaming) {
            TextField("对话名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("完成") {
                let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                model.deskAction(owner) { await $0.name(row.id, text) }
            }
        }
    }
}

// The open page may have fresher branch metadata than the project list. The list
// can in turn have the first page of children that the open page doesn't carry.
private func relatedParent(current: Chat?, listed: Chat?, app: String) -> Chat? {
    guard var parent = current ?? listed else { return nil }
    if parent.app.isEmpty { parent.app = app }
    if let listed, listed.id == parent.id, listed.app == parent.app {
        if !listed.children.isEmpty { parent.children = listed.children }
        if parent.branches.isEmpty { parent.branches = listed.branches }
        parent.childCount = max(parent.childCount, listed.childCount)
        parent.branchCount = max(parent.branchCount, listed.branchCount)
    }
    return parent
}

private struct RelatedEntry: Identifiable {
    let id: String
    let child: Chat?
    let item: DeskItem?

    var app: String { child?.app ?? item?.app ?? "" }

    func time(_ record: DeskRecord?) -> Int64 {
        let activity = max(child?.updated ?? 0, item?.at ?? 0, record?.started ?? 0, record?.ended ?? 0)
        return activity > 0 ? activity : max(child?.created ?? 0, item?.created ?? 0)
    }

    func name(_ record: DeskRecord?) -> String {
        [record?.title, item?.title, child?.title, item?.matter].compactMap { $0 }.first { !$0.isEmpty }
            ?? child?.id ?? item?.chat ?? ""
    }

    func summary(_ record: DeskRecord?) -> String {
        let line = DeskWords.line(record, item)
        if !line.isEmpty { return line }
        if let child, !child.step.isEmpty, child.status == "running" { return child.step }
        return child?.preview ?? ""
    }
}

private struct RelatedSnapshot {
    let total: Int
    let entries: [RelatedEntry]
    let moreChildren: Bool
    let partial: Bool

    init(parent: Chat, row: DeskRow?, full: [DeskItem], more: [Chat], hidden: Set<String>) {
        let root = rowKey(parent)
        var known: [String: Chat] = [:]
        var keys: [String] = []
        func add(_ raw: Chat) {
            var chat = raw
            if chat.app.isEmpty { chat.app = parent.app }
            let key = rowKey(chat)
            guard !chat.id.isEmpty, key != root, known[key] == nil else { return }
            known[key] = chat
            keys.append(key)
        }
        (parent.children + more).forEach(add)
        moreChildren = known.count < max(parent.childCount, parent.branchCount)
        parent.branches.forEach(add)
        var items: [String: DeskItem] = [:]
        for item in (row?.items ?? []) + full where items[item.key] == nil {
            items[item.key] = item
            if item.key != root && known[item.key] == nil { keys.append(item.key) }
        }
        partial = items.count < (row?.count ?? 0)
        let visible = keys.filter { !hidden.contains($0) }
        let reported = max(parent.childCount, parent.branchCount, (row?.count ?? 1) - 1)
        total = max(keys.count, reported) - (keys.count - visible.count)
        entries = visible.map { RelatedEntry(id: $0, child: known[$0], item: items[$0]) }
    }
}

private struct RelatedButton: View {
    let model: AppModel
    let parent: Chat
    let row: DeskRow?
    @Binding var showing: Bool
    let close: () -> Void

    var body: some View {
        let list = RelatedSnapshot(parent: parent, row: row, full: [],
                                   more: model.moreKids[rowKey(parent)] ?? [], hidden: model.hidden)
        if list.total > 0 {
            Button { showing = true } label: {
                HStack {
                    Label(String(list.total), systemImage: "arrow.triangle.branch").monospacedDigit()
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("子任务和相关对话，\(list.total)"))
            .accessibilityIdentifier("page.children")
            .sheet(isPresented: $showing) {
                RelatedConversations(model: model, row: row, parent: parent) { showing = false; close() }
            }
        }
    }
}

private struct RelatedConversations: View {
    let model: AppModel
    let row: DeskRow?
    let parent: Chat
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var all: [DeskItem]?
    @State private var filter = ""
    @State private var retry = 0

    private func matches(_ entry: RelatedEntry) -> Bool {
        let words = filter.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return true }
        let record = model.desk.record(entry.id)
        let fields = [entry.name(record), entry.summary(record), entry.app] + (entry.item?.oldNames ?? [])
        return words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(String(word)) } }
    }

    private func open(_ entry: RelatedEntry) {
        guard model.openItem?.key == rowKey(parent), !model.hidden.contains(entry.id) else { return }
        close()
        if let child = entry.child { model.openChild(child, parent: parent) }
        else if let item = entry.item { model.open(item) }
    }

    var body: some View {
        let snapshot = RelatedSnapshot(parent: parent, row: row, full: all ?? [],
                                       more: model.moreKids[rowKey(parent)] ?? [], hidden: model.hidden)
        let entries = snapshot.entries.filter(matches).sorted {
            $0.time(model.desk.record($0.id)) > $1.time(model.desk.record($1.id))
        }
        NavigationStack {
            List {
                ForEach(entries) { entry in
                    Button { open(entry) } label: {
                        RelatedLine(entry: entry, record: model.desk.record(entry.id), down: model.desk.down,
                                    assistant: Labels.sourceName(entry.app, catalog: model.catalog))
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 16))
                }
                if snapshot.partial && all == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                } else if snapshot.total > snapshot.entries.count {
                    Button {
                        if snapshot.moreChildren { model.moreChildren(parent) }
                        if snapshot.partial { retry += 1 }
                    } label: {
                        Text("显示更多").frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("子任务和相关对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                    }.accessibilityLabel(Text("返回"))
                }
                ToolbarItem(placement: .principal) {
                    Label(String(snapshot.total), systemImage: "arrow.triangle.branch")
                        .labelStyle(.titleAndIcon).font(.headline).monospacedDigit()
                        .accessibilityLabel(Text("子任务和相关对话，\(snapshot.total)"))
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .searchable(text: $filter)
            .task(id: "\(row?.id ?? "")|\(row?.count ?? 0)|\(retry)") {
                guard let row, row.count > row.items.count else { return }
                all = nil
                let items = await model.conversations(of: row)
                if !Task.isCancelled { all = items }
            }
        }
    }
}

private struct RelatedLine: View {
    let entry: RelatedEntry
    let record: DeskRecord?
    let down: Bool
    let assistant: String
    @Environment(\.dynamicTypeSize) private var size

    private var status: String { record?.state ?? entry.child?.status ?? "" }
    private var uncertain: Bool {
        record?.unverified == true || record?.stopUnconfirmed == true || (down && ["running", "waiting"].contains(status))
    }
    private var marker: (symbol: String, label: String)? {
        if uncertain { return ("clock", Labels.pick("待核实", english: "Unconfirmed")) }
        if record?.stopping == true { return ("stop.circle", Labels.pick("正在停下", english: "Stopping")) }
        switch status {
        case "running": return ("play.circle.fill", Labels.pick("正在做", english: "Running"))
        case "waiting": return ("questionmark.circle.fill", Labels.status(status))
        case "failed": return ("exclamationmark.triangle", Labels.status(status))
        case "stopped": return ("stop.circle", Labels.status(status))
        default: return nil
        }
    }

    var body: some View {
        let name = entry.name(record)
        let summary = uncertain ? (marker?.label ?? "") : entry.summary(record)
        let at = entry.time(record)
        let date = Date(timeIntervalSince1970: Double(at) / 1_000)
        let today = Calendar.current.isDateInToday(date)
        let stamp = at > 0 ? date.formatted(date: today ? .omitted : .numeric, time: .shortened) : ""
        let below = !today || size >= .xxLarge
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SourceMark(app: entry.app, size: 18)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                    Text(verbatim: name).font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let marker {
                        Image(systemName: marker.symbol)
                            .foregroundStyle(marker.symbol == "play.circle.fill" ? Gilt.gold : Color.secondary)
                    }
                    if !below && !stamp.isEmpty {
                        Text(verbatim: stamp).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
                if below && !stamp.isEmpty {
                    Text(verbatim: stamp).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                if !summary.isEmpty && summary != name {
                    Text(verbatim: summary).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(size.isAccessibilitySize ? 3 : 2)
                }
            }
            Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [assistant, name, marker?.label ?? "", stamp, summary]
            .filter { !$0.isEmpty }.joined(separator: ", ")))
    }
}
