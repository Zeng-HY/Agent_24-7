import SwiftUI
import TeleplyModel
import TeleplyState

/// The black bar of the first page and of 全部 (docs/ios-desk/design.md §4): held, it listens; tapped, it is a text box; what
/// waits for the person stands on it; and it is the one place that answers back.
struct HomeBar: View {
    let model: AppModel
    @Bindable var state: HomeState
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeBeside) private var beside
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var buttons = BarButtons()
    @State private var boundary: CGFloat = 0
    @State private var answerContentHeight: CGFloat = 0
    @State private var held: [HomeAsk]?
    @State private var confirmation: (key: SayBox.Address, target: SayTarget, text: String)?

    private var pending: HeldWords? {
        guard let typed = stage.typed, barPlace(model, beside: beside, about: typed.target) == .home else { return nil }
        return typed
    }

    private var speaking: SayBox.Words? {
        guard let words = model.sayBox.words, barPlace(model, beside: beside, about: words.target) == .home else { return nil }
        return words
    }

    var body: some View {
        let asks = held ?? model.home.asks
        let ask = speaking == nil ? expanded(asks) : nil
        VStack(spacing: 0) {
            if let words = speaking {
                BarSay(model: model, words: words, editAtHome: {
                    guard model.sayBox.edit(words) else { return }
                    state.turn(toAll: false)
                    state.write(to: words.target)
                })
            } else if state.typing {
                editor
            } else {
                resting(asks, ask)
            }
        }
        .environment(state)
        .environment(buttons)
        .coordinateSpace(.named("black.bar"))
        .holdToSay { point in hold(point, ask) }
        .simultaneousGesture(drag(ask))
        .scaleEffect(!still && stage.holding == "bar" ? 0.975 : 1)
        .animation(still ? nil : Look.grow, value: stage.holding == "bar")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.bar")
        // Only the visible panel disappears. A long answer can scroll inside that panel.
        .onChange(of: ask == nil ? 0 : boundary, initial: true) { _, height in
            state.questionHeight = max(0, height)
        }
        .onChange(of: stage.busy) { _, busy in held = busy ? asks : nil }
        .onChange(of: model.homePlace) { held = nil; confirmation = nil }
        .alert(L("上一条可能已执行，仍要发送修改后的内容吗？"),
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { proposed in
            Button("取消", role: .cancel) {}
            Button("发送") {
                guard model.sayBox[proposed.key] == proposed.text,
                      model.sayBox.sendDraft(proposed.key, to: proposed.target, confirmed: true) else { return }
                state.aim = nil
                state.rest()
            }
        }
        .onChange(of: pending?.id, initial: true) { accept() }
        .onChange(of: asks.map(\.id)) {
            if let chosen = state.asking, !asks.contains(where: { $0.id == chosen }) { state.asking = nil }
        }
    }

    private func expanded(_ asks: [HomeAsk]) -> HomeAsk? {
        guard !state.all, !state.typing, !state.scrolledAway else { return nil }
        let ready = asks.filter { !$0.record.cards.isEmpty }
        guard let ask = ready.first(where: { $0.id == state.asking }) ?? ready.first,
              ask.record.cards.first?.qid != state.foldedByHand else { return nil }
        return ask
    }

    private func resting(_ asks: [HomeAsk], _ ask: HomeAsk?) -> some View {
        var others = asks.filter { $0.id != ask?.id }
        if ask == nil, let index = others.firstIndex(where: { $0.id == state.asking }) {
            let chosen = others.remove(at: index)
            others.insert(chosen, at: 0)
        }
        // The first two already stand in the question's heading.
        let discs = Array(others.dropFirst(ask == nil ? 0 : 2).prefix(3))
        return BlackBar {
            if let ask {
                BarAnswers(model: model, ask: ask, others: others)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerContentHeight = $0 }
            } else if state.all, !state.find.isEmpty {
                BarFind(model: model, text: state.find, searchOnly: true) { state.find = "" }
            }
        } row: {
            HomeRow(model: model, state: state, discs: discs)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("black.bar")).minY } action: { boundary = $0 }
        }
    }

    private var editor: some View {
        let box = model.sayBox
        let key = (state.aim ?? model.freshTarget()).flatMap { box.address($0) }
        // Bind to this precise address so late keyboard writes cannot cross a recipient change.
        let draft = Binding<String>(get: { key.map { box[$0] } ?? "" },
                                    set: { value in if let key { box[key] = value } })
        return TypeBox(model: model, text: state.all ? $state.find : draft, aim: $state.aim, find: state.all,
                       send: { target, text in
                           guard !state.all, let key, key == box.address(target), box[key] == text else { return false }
                           if box.needsConfirmation(key) {
                               confirmation = (key, target, text)
                               return false
                           }
                           return box.sendDraft(key, to: target)
                       }, rest: { state.rest() }, back: { state.turn(toAll: false) }, rowStart: { boundary = $0 })
    }

    private func accept() {
        guard let typed = pending else { return }
        if state.all, typed.target == nil {
            state.find = typed.text
            state.typing = true
        } else {
            state.turn(toAll: false)
            guard let target = typed.target ?? model.freshTarget() else { return }
            model.sayBox.append(typed.text, to: target)
            state.write(to: target)
        }
        stage.typed = nil
    }

    private func hold(_ point: CGPoint, _ ask: HomeAsk?) -> HoldTarget? {
        guard !state.typing, !buttons.hit(point) else { return nil }
        if state.all {
            return HoldTarget(id: "bar", what: nil, name: L("按住，说要找哪件"), radius: Look.barRadius,
                              heard: { state.find = $0 })
        }
        if point.y < boundary, let ask, let card = ask.record.cards.first {
            let target: SayTarget = card.takesWords ? .answer(ask.item, qid: card.qid) : .chat(ask.item, quote: "")
            return HoldTarget(id: "bar", what: target, name: ask.name, radius: Look.barRadius)
        }
        guard let target = model.freshTarget() else { return nil }
        return HoldTarget(id: "bar", what: target, name: L("新的一件"), radius: Look.barRadius)
    }

    private func drag(_ ask: HomeAsk?) -> some Gesture {
        DragGesture(minimumDistance: 12).onEnded { value in
            let dy = value.translation.height
            guard stage.free, abs(dy) > abs(value.translation.width) else { return }
            // A scroll through matches or a transcript is not a request to leave them.
            guard speaking == nil else { return }
            let scrolls = ask != nil && answerContentHeight > boundary + 1
            if state.all || state.typing || scrolls, value.startLocation.y < boundary { return }
            if dy <= -44, !state.all {
                state.turn(toAll: true)
            } else if dy >= 36 {
                if state.typing { state.rest() }
                else if state.all { state.turn(toAll: false) }
                else if let card = ask?.record.cards.first { state.foldedByHand = card.qid }
            }
        }
    }
}

private struct HomeRow: View {
    let model: AppModel
    let state: HomeState
    let discs: [HomeAsk]
    @Environment(\.homeBeside) private var beside

    @ScaledMetric private var readable: CGFloat = 106
    @State private var width: CGFloat = 320

    private var prompt: String {
        if state.all { return L("按住，说要找哪件") }
        if (model.account?.devices.count ?? 0) >= 2, let label = model.device?.label, !label.isEmpty {
            return LF("按住，交给%@", label)
        }
        return L("按住，说件新的")
    }

    var body: some View {
        // Leave room for the prompt between two 54-point ends, even in a narrow column.
        let count = max(1, min(3, Int((width - 108 - readable) / 44)))
        HStack(spacing: 0) {
            if state.all {
                turn
            } else {
                Button { model.startNew(app: model.freshTarget()?.app) } label: { symbol("plus") }
                    .accessibilityLabel(Text("新建对话"))
                    .accessibilityIdentifier("home.new")
            }
            if barPlace(model, beside: beside, about: nil) == .home {
                BarLine(model: model) { middle }
            } else {
                middle
            }
            if state.all {
                if !state.find.isEmpty {
                    Button { state.find = "" } label: { symbol("xmark") }.accessibilityLabel(Text("清空"))
                }
            } else {
                ForEach(discs.prefix(count)) { ask in disc(ask) }
                turn
            }
        }
        .padding(.trailing, state.all && state.find.isEmpty ? 16 : 0)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .id(state.all)
    }

    private var middle: some View {
        let target = state.aim ?? model.freshTarget()
        let key = target.flatMap { model.sayBox.address($0) }
        let draft = state.all ? state.find : (key.map { model.sayBox[$0] } ?? "")
        let title = !state.all ? (target?.item?.title ?? "") : ""
        let preview = title.isEmpty ? draft : title + " · " + draft
        return Button {
            if state.all { state.typing = true } else { state.write(to: target) }
        } label: {
            Text(verbatim: draft.isEmpty ? prompt : preview)
                .scaledFont(17)
                .foregroundStyle(draft.isEmpty ? Look.onBlackDim : Look.onBlack)
                .lineLimit(draft.isEmpty ? nil : 2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: Look.barRow, alignment: .leading)
                .contentShape(Rectangle())
        }
        .environment(\.barWords, true)
        .accessibilityIdentifier("home.bar.text")
    }

    private var turn: some View {
        Button { state.turn(toAll: !state.all) } label: {
            symbol(state.all ? "list.bullet" : "square.grid.2x2")
        }
        .accessibilityLabel(state.all ? Text("回去") : Text("全部"))
        .accessibilityIdentifier("home.all")
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).scaledFont(19).frame(width: 54, height: Look.barRow).contentShape(Rectangle())
    }

    private func disc(_ ask: HomeAsk) -> some View {
        Button {
            if ask.record.cards.isEmpty {
                model.open(ask.item)
            } else {
                state.asking = ask.id
                state.scrolledAway = false
                state.foldedByHand = ""
            }
        } label: {
            AgentDisc(app: ask.item.app, size: 34, ring: .ask, onBlack: true)
                .frame(width: 44, height: Look.barRow).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: LF("%@，等你回答", ask.name)))
    }
}
