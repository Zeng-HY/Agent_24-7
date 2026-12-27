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
                question(card)
                    .environment(\.barWords, true)
                    .accessibilityAction(named: Text("说一句")) {
                        let target: SayTarget = card.takesWords ? .answer(ask.item, qid: card.qid) : .chat(ask.item, quote: "")
                        stage.typed = HeldWords(target: target, text: "")
                    }
                Choices(model: model, item: ask.item, card: card)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.question")
            .id(card.qid + card.id)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            AgentDisc(app: ask.item.app, size: 36, ring: .ask, onBlack: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: LF("%@，等你回答", ask.name)))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { heading }
                VStack(alignment: .leading, spacing: 2) { heading }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(others.prefix(2)) { other in
                    Button {
                        guard state.settled else { return }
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

    private func question(_ card: DeskCard) -> some View {
        let approval = card.kind == "approval"
        return Button {
            guard state.settled else { return }
            model.open(ask.item)
        } label: {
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

private struct Choices: View {
    let model: AppModel
    let item: DeskItem
    let card: DeskCard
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
                Button {
                    guard state.settled else { return }
                    model.open(item)
                } label: {
                    pill(L("打开回答"), primary: true, danger: false, going: false)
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
            Button { answer(option.key, dangerous: option.danger) } label: {
                pill(label, primary: first == option.key, danger: option.danger, going: going,
                     again: sure == option.key && card.sending.isEmpty)
            }
            .opacity(card.sending.isEmpty || going ? 1 : 0.45)
            .accessibilityIdentifier("home.answer." + option.key)
        }
    }

    private func pill(_ title: String, primary: Bool, danger: Bool, going: Bool, again: Bool = false) -> some View {
        let ink = danger ? Look.danger : (primary ? Look.black : Look.onBlack)
        return HStack(spacing: 6) {
            if going { DeskRing(size: 14, color: ink) }
            Text(verbatim: title)
                .scaledFont(16, .semibold)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .opacity(again ? 0 : 1)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 46)
        // The second tap needs longer words. They shrink into the button: were it to grow, its neighbour would come under the finger.
        .overlay {
            if again {
                Text(verbatim: LF("再点一次，%@", title))
                    .scaledFont(15, .semibold)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(ink)
                    .padding(.horizontal, 10)
            }
        }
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
        model.onDesk { await $0.answer(item.key, card.qid, DeskSay(option: key)) }
    }
}
