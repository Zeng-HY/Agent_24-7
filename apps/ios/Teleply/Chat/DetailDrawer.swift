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
            .overlay {
                if open {
                    Color.clear.contentShape(Rectangle()).onTapGesture { settle(false) }
                        .accessibilityHidden(true)
                }
            }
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
        let chat: Chat? = item.flatMap { model.chatsByKey[$0.key] } ?? model.chat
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
                    let count = max(chat?.childCount ?? 0, chat?.children.count ?? 0)
                    if count > 0 || (row?.count ?? 0) > 1 || chat?.branches.isEmpty == false {
                        let total = max(count, chat?.branches.count ?? 0, (row?.count ?? 1) - 1)
                        Button { showing = true } label: {
                            Label(String(total), systemImage: "arrow.triangle.branch").frame(minHeight: 44)
                        }
                        .accessibilityLabel(Text("子任务和相关对话，\(total)"))
                        .accessibilityIdentifier("page.children")
                        .sheet(isPresented: $showing) {
                            RelatedConversations(model: model, row: row, parent: chat) { showing = false; close() }
                        }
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
            }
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

private struct RelatedConversations: View {
    let model: AppModel
    let row: DeskRow?
    let parent: Chat?
    let close: () -> Void
    @State private var all: [DeskItem]?
    @State private var filter = ""

    private var children: [Chat] {
        guard let parent else { return [] }
        var keys: Set<String> = []
        let more = model.moreKids[rowKey(parent)] ?? []
        return (parent.children + more + parent.branches).filter { keys.insert(rowKey($0)).inserted }
    }

    var body: some View {
        let known = Set(children.map { rowKey($0) })
        let rows = (all ?? row?.items ?? []).filter { !known.contains($0.key) && $0.key != model.openItem?.key }
        NavigationStack {
            List {
                ForEach(children.filter { matches($0.title, $0.preview) }, id: \.self) { child in
                    Button { close(); model.openChild(child, parent: parent) } label: {
                        line(child.title, child.preview, app: child.app.isEmpty ? model.app : child.app)
                    }
                }
                ForEach(rows.filter { matches($0.title, $0.line) }) { item in
                    Button { close(); model.open(item) } label: { line(item.title, item.line, app: item.app) }
                }
                if let parent, parent.childCount > parent.children.count + (model.moreKids[rowKey(parent)]?.count ?? 0) {
                    Button("显示更多") { model.moreChildren(parent) }
                }
            }
            .listStyle(.plain)
            .navigationTitle("子任务和相关对话")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter)
            .task { if let row { all = await model.conversations(of: row) } }
        }
    }

    private func matches(_ title: String, _ preview: String) -> Bool {
        filter.isEmpty || title.localizedCaseInsensitiveContains(filter) || preview.localizedCaseInsensitiveContains(filter)
    }

    private func line(_ title: String, _ preview: String, app: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SourceMark(app: app, size: 16)
                Text(verbatim: title).font(.headline).lineLimit(1)
            }
            if !preview.isEmpty { Text(verbatim: preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}
