import SwiftUI
import TeleplyModel
import TeleplyState

struct BarAnswers: View {
    let model: AppModel
    let ask: HomeAsk
    let others: [HomeAsk]
    @Environment(HomeState.self) private var state
    @Environment(HoldStage.self) private var stage

    var body: some View {
        if let card = ask.record.cards.first {
            VStack(alignment: .leading, spacing: 8) {
                header
                HomeQuestion(card: card) { model.open(ask.item) }
                    .environment(\.barWords, true)
                    .accessibilityAction(named: Text("说一句")) {
                        let target: SayTarget = card.takesWords ? .answer(ask.item, qid: card.qid) : .chat(ask.item, quote: "")
                        stage.typed = HeldWords(target: target, text: "")
                    }
                HomeChoices(model: model, item: ask.item, card: card, owner: model.desk.bindingID) { model.open(ask.item) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.question")
            .id([String(model.desk.bindingID), ask.item.key, card.qid, card.id])
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            AgentDisc(app: ask.item.app, size: 36, ring: .ask, onBlack: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: LF("%@，等你回答", ask.name)))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { heading }
                VStack(alignment: .leading, spacing: 2) { heading }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if ask.row.count > 1 {
                HomeGroupButton(row: ask.row, fullLabel: others.isEmpty)
                    .foregroundStyle(Look.onBlackDim)
                    .barButton()
            }
            HStack(spacing: 0) {
                ForEach(others.prefix(2)) { other in
                    Button {
                        if other.record.cards.isEmpty {
                            model.open(other.item)
                        } else {
                            state.asking = other.id
                            state.scrolledAway = false
                            state.foldedByHand = ""
                        }
                    } label: {
                        AgentDisc(app: other.item.app, size: 30, ring: .ask, onBlack: true)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(verbatim: LF("%@，等你回答", other.name)))
                }
            }
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder private var heading: some View {
        Text(verbatim: ask.name).scaledFont(16, .semibold).lineLimit(2).accessibilityHidden(true)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = Int64(context.date.timeIntervalSince1970 * 1_000) + model.desk.book.offset
            Text(verbatim: DeskWords.time(ask.record, ask.item, now: now))
                .scaledFont(14).monospacedDigit().foregroundStyle(Look.onBlackDim)
        }
    }

}

struct HomeQuestion: View {
    let card: DeskCard
    let open: () -> Void

    var body: some View {
        let approval = card.kind == "approval"
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: approval ? card.title : DeskWords.question(card))
                    .scaledFont(17, lineHeight: 1.45)
                    .lineLimit(3)
                    .padding(.horizontal, 2)
                if approval, !card.detail.isEmpty {
                    Text(verbatim: card.detail)
                        .scaledFont(14, design: .monospaced)
                        .lineLimit(4)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Look.solid(0x1D1D22), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

struct HomeChoices: View {
    let model: AppModel
    let item: DeskItem
    let card: DeskCard
    let owner: Int
    let open: () -> Void
    @Environment(HomeState.self) private var state
    @State private var sure: String?
    @State private var born = Date()

    var body: some View {
        VStack(spacing: 8) {
            if let options = DeskWords.quick(card) {
                let first = options.first { !$0.danger }?.key
                ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { index in
                    let pair = Array(options.dropFirst(index).prefix(2))
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 9) { buttons(pair, first: first) }
                        VStack(spacing: 8) { buttons(pair, first: first) }
                    }
                }
            } else {
                Button(action: open) {
                    pill(L(card.answerable ? "打开回答" : "打开看看"), primary: true, danger: false, going: false)
                }
            }
            if !card.skip.isEmpty {
                Button { answer("skip") } label: {
                    HStack {
                        if card.sending == "skip" { DeskRing(color: Look.onBlack) }
                        Text(LK(card.skip)).scaledFont(16).foregroundStyle(Look.onBlackDim)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .opacity(card.sending.isEmpty || card.sending == "skip" ? 1 : 0.45)
                .accessibilityIdentifier("home.answer.skip")
            }
        }
        .disabled(!card.sending.isEmpty)
        .onChange(of: card.sending) { sure = nil }
        .task(id: sure) {
            guard let sure, !sure.isEmpty else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, self.sure == sure { self.sure = nil }
        }
    }

    private func buttons(_ options: [DeskOption], first: String?) -> some View {
        ForEach(options) { option in
            let going = card.sending == option.key
            let label = L(option.label)
            let title = sure == option.key && card.sending.isEmpty ? LF("再点一次，%@", label) : label
            Button { answer(option.key, dangerous: option.danger) } label: {
                pill(label, primary: first == option.key, danger: option.danger, going: going, title: title)
            }
            .opacity(card.sending.isEmpty || going ? 1 : 0.45)
            .accessibilityIdentifier("home.answer." + option.key)
        }
    }

    private func pill(_ label: String, primary: Bool, danger: Bool, going: Bool, title: String? = nil) -> some View {
        let ink = danger ? Look.danger : (primary ? Look.black : Look.onBlack)
        // The second tap must land on the same button. Measure only the original label.
        return Text(verbatim: label)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(0)
            .frame(maxWidth: .infinity, minHeight: 30)
            .overlay {
                HStack(spacing: 6) {
                    if going { DeskRing(size: 14, color: ink) }
                    Text(verbatim: title ?? label).lineLimit(3).minimumScaleFactor(0.6)
                }
            }
            .scaledFont(16, .semibold)
            .multilineTextAlignment(.center)
            .accessibilityLabel(Text(verbatim: title ?? label))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(primary ? Look.onBlack : Look.button, in: RoundedRectangle(cornerRadius: 23))
            .contentShape(Rectangle())
    }

    private func answer(_ key: String, dangerous: Bool = false) {
        // A changed approval can keep its qid. Never confirm a replacement with the old tap.
        guard state.settled, Date().timeIntervalSince(born) >= DeskAnswers.deaf,
              let live = model.desk.record(item.key)?.cards.first,
              live.qid == card.qid, live.id == card.id, live.sending.isEmpty else { return }
        if dangerous, sure != key {
            sure = key
            return
        }
        sure = nil
        model.deskAction(owner) { await $0.answer(item.key, card.qid, DeskSay(option: key), pendingID: card.id) }
    }
}
