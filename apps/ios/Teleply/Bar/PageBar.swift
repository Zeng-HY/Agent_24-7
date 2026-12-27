import SwiftUI
import TeleplyModel
import TeleplyState

/// Something stands on the page's bar that has to be seen now (the three seconds, a failure, words for somebody else): then the
/// page shows the bar even while its card is open, and the card comes back afterwards.
func pageBarSpeaks(_ model: AppModel, _ stage: HoldStage, beside: Bool) -> Bool {
    if let words = model.sayBox.words, barPlace(model, beside: beside, about: words.target) == .page { return true }
    return stage.other != nil || forSomeoneElse(model, stage, beside: beside) != nil
}

private func forSomeoneElse(_ model: AppModel, _ stage: HoldStage, beside: Bool) -> HeldWords? {
    guard let typed = stage.typed, !typed.goOn(model.openItem),
          barPlace(model, beside: beside, about: typed.target) == .page else { return nil }
    return typed
}

/// The black bar of a conversation at rest (docs/ios-desk/design.md §7.2), in the place of the input card. [typing] true: the
/// card stands there instead, with the keyboard. [plus]: the ＋ with its menu, drawn by the page, which has the files. [picking]:
/// photos or files are being chosen from it. That window belongs to the ＋ and would close with it, so the ＋ stays.
struct PageBar<Plus: View>: View {
    let model: AppModel
    @Binding var typing: Bool
    var picking = false
    @ViewBuilder let plus: Plus
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeBeside) private var beside
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var buttons = BarButtons()
    @State private var otherText = ""
    @State private var otherAim: SayTarget?
    @State private var unfolded = ""
    @State private var finished: Date?
    @State private var width: CGFloat = 320
    @ScaledMetric private var readable: CGFloat = 106

    private struct Shown {
        let record: DeskRecord?
        let words: SayBox.Words?
        let line: BarWords?
        let lights: [Light]
        let legacy: Bool
    }
    @State private var stood = Stood<String?, Shown>()

    private var record: DeskRecord? { model.openRecord }
    private var pending: HeldWords? { forSomeoneElse(model, stage, beside: beside) }

    var body: some View {
        let live = record
        let speaking: SayBox.Words? = model.sayBox.words.flatMap { barPlace(model, beside: beside, about: $0.target) == .page ? $0 : nil }
        let shown = stood.shown(Shown(record: live, words: speaking, line: beside ? nil : barLine(model, stage),
                                      lights: beside ? [] : otherLights(model),
                                      legacy: live == nil && model.conversation.control.running),
                                of: model.openItem?.key, still: stage.busy || model.screen != .reading)
        let rec = shown.record
        VStack(spacing: 0) {
            if let words = shown.words {
                BarSay(model: model, words: words, arrives: true)
            } else if let other = stage.other {
                TypeBox(model: model, text: $otherText, aim: $otherAim, find: false, send: { target, text in
                    model.sayBox.propose(target, text, open: false, wait: false)
                }, close: { clearOther() })
                .id(other.id)
            } else {
                resting(shown)
            }
        }
        .environment(buttons)
        .coordinateSpace(.named("black.bar"))
        .holdToSay { point in hold(point, rec) }
        .scaleEffect(!still && stage.holding == "bar|page" ? 0.975 : 1)
        .animation(still ? nil : Look.grow, value: stage.holding == "bar|page")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page.bar")
        .onChange(of: model.openItem?.key) {
            unfolded = ""
            finished = nil
            leaveOther()
        }
        .onDisappear { leaveOther() }
        .onChange(of: pending?.id, initial: true) {
            guard let typed = pending else { return }
            otherText = typed.text
            otherAim = typed.target
            stage.other = typed
            stage.typed = nil
        }
        .onChange(of: rec) { old, new in
            if old?.turn != new?.turn || new?.state != "running" { unfolded = "" }
            if old?.key == new?.key, old?.state == "running", new?.state == "done" {
                finished = .now
            } else if new?.state != "done" || old?.key != new?.key {
                finished = nil
            }
        }
        .task(id: finished) {
            guard finished != nil else { return }
            try? await Task.sleep(for: .milliseconds(1_500))
            if !Task.isCancelled { finished = nil }
        }
    }

    // A single navigation can change the open item and remove the bar. Only the first callback still has the draft.
    private func leaveOther() {
        if !otherText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let target = otherAim ?? stage.other?.target {
            model.keepAsDraft(SayBox.Words(id: UUID().uuidString, target: target, text: otherText))
        }
        clearOther()
    }

    private func clearOther() {
        stage.other = nil
        otherText = ""
        otherAim = nil
    }

    private func hold(_ point: CGPoint, _ rec: DeskRecord?) -> HoldTarget? {
        guard stage.other == nil, !buttons.hit(point), let item = model.openItem else { return nil }
        let target: SayTarget
        if let card = rec?.cards.first, card.takesWords { target = .answer(item, qid: card.qid) }
        else { target = .chat(item, quote: "") }
        return HoldTarget(id: "bar|page", what: target, name: item.title, radius: Look.barRadius)
    }

    private func resting(_ shown: Shown) -> some View {
        let rec = shown.record
        let mode = PageMode(record: rec, legacy: shown.legacy, finished: finished != nil)
        let limit = max(1, min(3, Int((width - 60 - readable) / 44)))
        let open = mode.turn != nil && mode.turn == unfolded
        return BlackBar(from: buttons.panel) {
            if open, let plan = rec?.plan { PageSteps(plan: plan) }
        } row: {
            HStack(spacing: 0) {
                leading(mode).frame(width: 54)
                if beside {
                    middle(mode, open: open)
                } else {
                    BarLine(model: model, line: shown.line, minds: model.screen == .reading,
                            tap: { unfolded = ""; typing = true }) { middle(mode, open: open) }
                    OtherDiscs(model: model, lights: Array(shown.lights.prefix(limit)))
                }
            }
            .padding(.trailing, beside ? 16 : 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }

    @ViewBuilder private func leading(_ mode: PageMode) -> some View {
        switch picking ? PageMode.idle : mode {
        case .finished:
            PageRing(progress: 1)
                .overlay { Image(systemName: "checkmark").scaledFont(15, .semibold) }
                .accessibilityHidden(true)
        case .stopping:
            DeskRing(size: 30, color: Look.onBlack).accessibilityHidden(true)
        case .running(let rec):
            if rec.canStop { stop(rec) }
            else { PageRing(progress: progress(rec)).accessibilityHidden(true) }
        case .waiting(let rec) where rec.canStop: stop(rec)
        default:
            plus.menuStyle(.button).buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44).barButton()
        }
    }

    private func progress(_ rec: DeskRecord) -> Double? {
        guard let plan = rec.plan, plan.total > 0 else { return nil }
        return Double(plan.done) / Double(plan.total)
    }

    private func stop(_ rec: DeskRecord) -> some View {
        Button {
            guard let live = record, live.key == rec.key, live.turn == rec.turn,
                  live.active, live.canStop, !live.stopping else { return }
            model.onDesk { await $0.stop(rec.key) }
        } label: {
            ZStack {
                if rec.state == "running" { PageRing(progress: progress(rec)) }
                RoundedRectangle(cornerRadius: 3).fill(Look.onBlack).frame(width: 10, height: 10)
            }
            .frame(width: 54, height: Look.barRow)
            .contentShape(Rectangle())
        }
        .id(rec.key + "|" + rec.turn)
        .accessibilityLabel(Text("停下"))
        .accessibilityIdentifier("page.stop")
    }

    private func middle(_ mode: PageMode, open: Bool) -> some View {
        let draft = model.conversation.draft
        let showDraft: Bool
        switch mode {
        case .stopping, .finished: showDraft = false
        default: showDraft = !draft.isEmpty
        }
        return Button {
            if !showDraft, let turn = mode.turn, !open { unfolded = turn }
            else { unfolded = ""; typing = true }
        } label: {
            Text(verbatim: showDraft ? draft : mode.label(model, open: open))
                .scaledFont(17)
                .foregroundStyle(!showDraft && (mode.hint || open) ? Look.onBlackDim : Look.onBlack)
                .lineLimit(!showDraft && mode.hint ? nil : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: Look.barRow, alignment: .leading)
                .contentShape(Rectangle())
        }
        .environment(\.barWords, true)
        .accessibilityIdentifier("page.bar.text")
    }
}

private enum PageMode {
    case idle, legacy, finished, stopping
    case running(DeskRecord), waiting(DeskRecord)

    init(record: DeskRecord?, legacy: Bool, finished: Bool) {
        if record?.stopping == true { self = .stopping }
        else if finished { self = .finished }
        else if let record, record.state == "waiting" { self = .waiting(record) }
        else if let record, record.state == "running" { self = .running(record) }
        else if legacy { self = .legacy }
        else { self = .idle }
    }

    var turn: String? {
        guard case .running(let rec) = self, rec.plan?.items.isEmpty == false else { return nil }
        return rec.key + "|" + rec.turn
    }

    var hint: Bool {
        switch self {
        case .idle, .waiting: return true
        default: return false
        }
    }

    func label(_ model: AppModel, open: Bool) -> String {
        let resume = L("按住，接着说")
        switch self {
        case .idle: return resume
        case .legacy:
            guard let item = model.openItem else { return resume }
            return LF("%@ 在做", Labels.sourceName(item.app, catalog: model.catalog))
        case .stopping: return L("正在停下")
        case .finished: return L("做完了")
        case .waiting(let rec): return rec.cards.first?.takesWords == true ? L("按住，用自己的话说") : resume
        case .running(let rec):
            let name = Labels.sourceName(rec.app, catalog: model.catalog)
            if open { return resume }
            return DeskWords.pill(rec, name, unfolded: false, now: model.desk.clock).words
        }
    }
}

private struct PageRing: View {
    let progress: Double?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || progress != nil)) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.8) / 2.8 * 360
            ZStack {
                Circle().stroke(Look.onBlack.opacity(0.22), lineWidth: 2.8)
                Circle().trim(from: 0, to: CGFloat(min(1, max(0, progress ?? 0.23))))
                    .stroke(Look.onBlack, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                    .rotationEffect(.degrees(progress == nil && !still ? angle : -90))
            }
            .padding(1.4)
        }
        .frame(width: 32, height: 32)
    }
}

private struct PageSteps: View {
    let plan: DeskPlan

    var body: some View {
        if plan.items.count > 6 {
            ScrollView { list }.frame(height: 260)
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(plan.items.enumerated()), id: \.offset) { _, step in stepLine(step) }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private func stepLine(_ step: DeskStep) -> some View {
        let state = stepState(step.state)
        let here = state == "now"
        let mark: (String, CGFloat) = switch state {
        case "done": ("checkmark", 11)
        case "failed": ("xmark", 11)
        case "skipped": ("minus", 11)
        default: ("circle.fill", here ? 8 : 6)
        }
        let ink = state == "failed" ? Look.danger : (here ? Look.onBlack : Look.onBlackDim)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: mark.0)
                .scaledFont(mark.1, .semibold)
                .foregroundStyle(state == "todo" ? Look.onBlackDim.opacity(0.55) : ink)
                .frame(width: 18)
            Text(verbatim: step.text)
                .scaledFont(16, here ? .medium : .regular)
                .foregroundStyle(state == "failed" ? Look.onBlack : ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state == "failed" || state == "skipped" {
                Text(verbatim: stepWord(state)).scaledFont(13).foregroundStyle(ink)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: step.text + DeskWords.colon + stepWord(state)))
    }
}

private struct Light: Identifiable {
    let item: DeskItem
    let name: String
    let ring: AgentDisc.Ring
    nonisolated var id: String { item.key }
}

private func otherLights(_ model: AppModel) -> [Light] {
    let board = model.home
    let key = model.openItem?.key
    var result: [Light] = []
    for ask in board.asks where ask.id != key {
        result.append(Light(item: ask.item, name: ask.name, ring: .ask))
        if result.count == 3 { return result }
    }
    for thing in board.things where thing.fresh && thing.top.key != key {
        result.append(Light(item: thing.top, name: thing.name, ring: .fresh))
        if result.count == 3 { break }
    }
    return result
}

private struct OtherDiscs: View {
    let model: AppModel
    let lights: [Light]

    var body: some View {
        ForEach(Array(lights.enumerated()), id: \.element.id) { index, light in
            let label = light.ring == .ask ? LF("%@，等你回答", light.name) : LF("%@，做完了，还没看", light.name)
            Button { model.open(light.item) } label: {
                AgentDisc(app: light.item.app, size: 34, ring: light.ring, onBlack: true)
                    .frame(width: 44, height: Look.barRow)
                    .contentShape(Rectangle())
            }
            .id(index)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("page.other.\(index)")
        }
    }
}
