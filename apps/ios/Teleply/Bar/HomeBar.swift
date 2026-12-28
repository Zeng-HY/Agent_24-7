import SwiftUI
import TeleplyModel
import TeleplyState

/// Search, new conversation, dictation and the selected question share the bottom safe area.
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
        // Approval actions (including hand.option_key) belong to the conversation's answer panel.
        let asks = held ?? state.directory.asks.filter { ask in
            guard ask.record.cards.first?.kind != "approval", let topic = state.directory.topics[ask.id] else { return false }
            return state.shows(topic)
        }
        let ask = speaking == nil ? expanded(asks) : nil
        VStack(spacing: 0) {
            if let words = speaking {
                BarSay(model: model, words: words, editAtHome: {
                    guard model.sayBox.edit(words) else { return }
                    state.turn(toAll: false)
                    state.write(to: words.target)
                })
            } else if state.searching {
                HomeSearchBox(state: state)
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
        guard !state.searching, state.asking != nil, !state.all, !state.typing, !state.scrolledAway else { return nil }
        let ready = asks.filter { !$0.record.cards.isEmpty }
        guard let ask = ready.first(where: { $0.id == state.asking }),
              ask.record.cards.first?.qid != state.foldedByHand else { return nil }
        return ask
    }

    @ViewBuilder private func resting(_ asks: [HomeAsk], _ ask: HomeAsk?) -> some View {
        let others = asks.filter { $0.id != ask?.id }
        if let ask {
            BlackBar {
                BarAnswers(model: model, ask: ask, others: others)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerContentHeight = $0 }
            } row: {
                Button("收起") { state.asking = nil }
                    .frame(minHeight: 44).barButton()
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("black.bar")).minY } action: { boundary = $0 }
            }
        } else {
            HomeDock(model: model, state: state)
        }
    }

    private var editor: some View {
        let box = model.sayBox
        let key = (state.aim ?? model.freshTarget()).flatMap { box.address($0) }
        // Bind to this precise address so late keyboard writes cannot cross a recipient change.
        let draft = Binding<String>(get: { key.map { box[$0] } ?? "" },
                                    set: { value in if let key { box[key] = value } })
        return TypeBox(model: model, text: draft, aim: $state.aim, find: false,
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
        if typed.target == nil {
            state.searching = true
            state.find = typed.text
            state.typing = false
        } else {
            state.turn(toAll: false)
            guard let target = typed.target ?? model.freshTarget() else { return }
            model.sayBox.append(typed.text, to: target)
            state.write(to: target)
        }
        stage.typed = nil
    }

    private func hold(_ point: CGPoint, _ ask: HomeAsk?) -> HoldTarget? {
        guard !state.typing, !buttons.hit(point), state.searching || ask != nil else { return nil }
        if state.searching {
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
            guard stage.free, !state.searching, !state.tuning, abs(dy) > abs(value.translation.width) else { return }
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


struct HomeTool: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(active ? Color.black : HomeInk.text)
                .frame(width: 40, height: 40)
                .background(active ? Gilt.gold : .clear, in: Circle())
                .frame(minWidth: 48, minHeight: 50)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct HomeDock: View {
    let model: AppModel
    let state: HomeState
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeBeside) private var beside

    @State private var ordering = false

    private var sortText: String {
        switch state.order {
        case .newest: L("最新在上")
        case .oldest: L("最早在上")
        case .created: L("按新建时间")
        }
    }

    private var groupText: String {
        switch state.sort {
        case .state: L("不分组")
        case .project: L("按项目")
        case .who: L("按助手")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if barPlace(model, beside: beside, about: nil) == .home, barLine(model, stage) != nil {
                BarLine(model: model) { EmptyView() }
                    .padding(.horizontal, 16).background(Look.black, in: Capsule())
            }
            if let recipient = state.aim ?? model.freshTarget(), let key = model.sayBox.address(recipient),
               !model.sayBox[key].isEmpty {
                Button {
                    state.turn(toAll: false)
                    state.write(to: recipient)
                } label: {
                    Label(model.sayBox[key], systemImage: "pencil").lineLimit(1)
                        .padding(.horizontal, 16).frame(minHeight: 44).glassEffect(.regular, in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("home.bar.text")
            }
            if state.tuning {
                HStack(spacing: 4) {
                    sourceChoices
                    if state.sources(model).count > 1 {
                        HomeTool(symbol: "arrow.up.arrow.down", label: L("助手顺序")) { ordering = true }
                            .accessibilityIdentifier("home.sources.order")
                    }
                }
            }
            HStack(spacing: 4) {
                HStack(spacing: 0) {
                    if state.tuning {
                        controls
                    } else {
                        HomeTool(symbol: "magnifyingglass", label: L("搜索")) { state.scrolling = false; state.searching = true }
                            .accessibilityIdentifier("home.search")
                            .holdToSay(after: 0.38) { _ in
                                HoldTarget(id: "find", what: nil, name: L("搜索"), heard: {
                                    state.find = $0
                                    state.searching = true
                                })
                            }
                        HomeTool(symbol: "slider.horizontal.3", label: L("排序"), active: !state.included.isEmpty) {
                            state.tuning = true
                        }.accessibilityIdentifier("home.tune")
                        layout
                    }
                }
                .padding(.horizontal, 4).glassEffect(.regular, in: Capsule())
                Spacer(minLength: 0)
                if state.tuning {
                    HomeTool(symbol: "checkmark", label: L("完成")) { state.tuning = false }
                        .accessibilityIdentifier("home.tune.done")
                } else {
                    HomeTool(symbol: "keyboard", label: L("改成打字")) {
                        guard let target = model.freshTarget() else { return }
                        state.turn(toAll: false)
                        state.write(to: target)
                    }
                    .accessibilityHint(Text("按住，接着说"))
                    .accessibilityIdentifier("home.type")
                    .holdToSay(after: 0.38) { _ in
                        guard let target = model.freshTarget() else { return nil }
                        let type = HoldAction(id: "type", title: L("改成打字"), symbol: "keyboard") {
                            state.turn(toAll: false)
                            state.write(to: target)
                        }
                        return HoldTarget(id: "bar", what: target, name: L("新的一件"), actions: [type], radius: 29)
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 5)
        .accessibilityAction(.escape) { state.tuning = false }
        .sheet(isPresented: $ordering) {
            AssistantOrderSheet(model: model, state: state)
        }
        .onChange(of: model.homePlace) { ordering = false }
    }

    private var layout: some View {
        HomeTool(symbol: state.all ? "list.bullet" : "square.grid.2x2",
                 label: state.all ? L("展开对话列表") : L("全部")) {
            state.turn(toAll: !state.all)
        }.accessibilityIdentifier("home.all")
    }

    private var sourceChoices: some View {
        let apps = state.sources(model)
        return ScrollView(.horizontal) {
            HStack(spacing: 5) {
                HomeTool(symbol: "arrow.counterclockwise", label: L("全部应用")) { state.select(nil, from: apps) }
                    .accessibilityIdentifier("home.sources.all")
                ForEach(apps, id: \.self) { app in
                    let selected = state.allows(app)
                    Button {
                        state.select(app, from: apps)
                    } label: {
                        SourceMark(app: app, size: 22)
                            .frame(width: 44, height: 44)
                            .background(selected ? Gilt.gold.opacity(0.19) : HomeInk.under, in: Circle())
                            .overlay(alignment: .bottomTrailing) {
                                if selected {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.black).frame(width: 16, height: 16)
                                        .background(Gilt.gold, in: Circle())
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: model.catalog.name(app)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("home.source." + app)
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var controls: some View {
        HomeTool(symbol: state.order == .created ? "calendar" : state.order == .newest ? "arrow.up" : "arrow.down",
                 label: sortText) {
            switch state.order {
            case .newest: state.order = .oldest
            case .oldest: state.order = .created
            case .created: state.order = .newest
            }
        }.accessibilityIdentifier("home.order")
        HomeTool(symbol: state.sort == .state ? "line.3.horizontal" : state.sort == .project ? "folder" : "person.2",
                 label: groupText) {
            switch state.sort {
            case .state: state.sort = .project
            case .project: state.sort = .who
            case .who: state.sort = .state
            }
        }.accessibilityIdentifier("all.sort." + state.sort.rawValue)
        HomeTool(symbol: "bubble.left", label: L("带一行回复"), active: state.preview) {
            state.preview.toggle()
        }.accessibilityIdentifier("home.preview")
        HomeTool(symbol: "gearshape", label: L("设置")) {
            state.tuning = false
            state.quick = .settings
        }.accessibilityIdentifier("home.settings")
    }
}

private struct AssistantOrderSheet: View {
    let model: AppModel
    let state: HomeState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let apps = state.sources(model)
        NavigationStack {
            List(apps, id: \.self) { app in
                HStack(spacing: 4) {
                    SourceMark(app: app, size: 20).padding(.trailing, 6)
                    Text(verbatim: model.catalog.name(app)).font(.body).layoutPriority(1)
                    Spacer(minLength: 0)
                    moveButton(app, up: true, disabled: app == apps.first)
                    moveButton(app, up: false, disabled: app == apps.last)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 10))
            }
            .listStyle(.plain)
            .navigationTitle(L("助手顺序"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { state.resetAssistantOrder() } label: {
                        Image(systemName: "arrow.counterclockwise").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(state.assistantOrder.ids.isEmpty)
                    .accessibilityLabel(Text(verbatim: L("恢复默认顺序")))
                    .accessibilityIdentifier("home.sources.order.reset")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "checkmark").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text("完成"))
                    .accessibilityIdentifier("home.sources.order.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func moveButton(_ app: String, up: Bool, disabled: Bool) -> some View {
        Button {
            state.moveAssistant(app, by: up ? -1 : 1, model: model)
        } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(Text(verbatim: LF(up ? "上移 %@" : "下移 %@", model.catalog.name(app))))
        .accessibilityIdentifier("home.sources.order." + (up ? "up." : "down.") + app)
    }
}
