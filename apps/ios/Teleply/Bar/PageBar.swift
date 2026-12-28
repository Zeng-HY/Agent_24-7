import SwiftUI
import TeleplyModel
import TeleplyState

/// Something stands on the page's bar that has to be seen now (the three seconds, a failure, words for somebody else): then the
/// page shows the bar even while its card is open, and the card comes back afterwards.
func pageBarSpeaks(_ model: AppModel, _ stage: HoldStage, beside: Bool) -> Bool {
    if let words = model.sayBox.words, barPlace(model, stage, beside: beside, about: words.target) == .page { return true }
    return stage.other != nil || forSomeoneElse(model, stage, beside: beside) != nil
}

private func forSomeoneElse(_ model: AppModel, _ stage: HoldStage, beside: Bool) -> HeldWords? {
    guard let typed = stage.typed, !typed.goOn(model.openItem),
          barPlace(model, stage, beside: beside, about: typed.target) == .page else { return nil }
    return typed
}

/// The plus, draft and microphone keep their positions independently of the live turn.
struct PageBar<Plus: View>: View {
    let model: AppModel
    let voice: VoiceInput
    @Binding var typing: Bool
    var picking = false
    @ViewBuilder let plus: Plus
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeBeside) private var beside
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var buttons = BarButtons()
    @State private var otherText = ""
    @State private var otherAim: SayTarget?

    private var record: DeskRecord? { model.desk.record(of: model.conversation.key) }
    private var pending: HeldWords? { forSomeoneElse(model, stage, beside: beside) }

    var body: some View {
        let rec = record
        VStack(spacing: 0) {
            if let words = model.sayBox.words, barPlace(model, stage, beside: beside, about: words.target) == .page {
                BarSay(model: model, words: words)
            } else if let other = stage.other {
                TypeBox(model: model, text: $otherText, aim: $otherAim, send: { target, text in
                    model.sayBox.propose(target, text, open: false, wait: false)
                    return true
                }, close: { clearOther() })
                .id(other.id)
            } else {
                resting(rec)
            }
        }
        .environment(buttons)
        .coordinateSpace(.named("black.bar"))
        .holdToSay(after: 0.38) { point in hold(point, rec) }
        .scaleEffect(!still && stage.holding == "bar|page" ? 0.975 : 1)
        .animation(still ? nil : Look.grow, value: stage.holding == "bar|page")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page.bar")
        .onChange(of: pending?.id, initial: true) { takeOther() }
        .onChange(of: model.openItem?.key) {
            leaveOther()
        }
        .onChange(of: model.conversation.key) {
            leaveOther()
        }
        .onChange(of: voice.active) { if !voice.active, !model.conversation.draft.isEmpty { typing = true } }
        .onChange(of: model.conversation.draftReset) {
            if !voice.active, !model.conversation.draft.isEmpty, !picking { typing = true }
        }
        .onDisappear {
            stage.dictating = false
            leaveOther()
        }
    }

    /// Words for somebody else than this conversation: the bar is a text box for them until they are sent or dropped.
    private func takeOther() {
        guard let typed = pending else { return }
        leaveOther()
        stage.other = typed
        otherText = typed.text
        otherAim = typed.target
        stage.typed = nil
    }

    // A single navigation can change both keys and remove the bar. Only the first callback still has the draft.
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
        guard !picking, !voice.active, stage.other == nil, !buttons.hit(point), let item = model.openItem else { return nil }
        let target: SayTarget
        if let card = rec?.cards.first, card.takesWords { target = .answer(item, qid: card.qid) }
        else { target = .chat(item, quote: "") }
        return HoldTarget(id: "bar|page", what: target, name: item.title, radius: Look.barRadius)
    }

    private func resting(_ rec: DeskRecord?) -> some View {
        let draft = model.conversation.draft
        return VStack(spacing: 6) {
            if let error = model.workspace.error { Text(verbatim: error).font(.footnote).foregroundStyle(.red) }
            if barPlace(model, stage, beside: beside, about: nil) == .page, model.notice == nil || rec == nil,
               barLine(model, stage) != nil {
                BarLine(model: model) { EmptyView() }
                    .padding(.horizontal, 14).background(Look.black, in: Capsule())
            }
            if let pill = voice.pill { VoicePillLine(voice: voice, pill: pill) }
            if voice.active { VoiceLive(voice: voice) }
            HStack(spacing: 10) {
                plus.buttonStyle(.plain)
                    .disabled(voice.active)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .barButton()
                HStack(spacing: 0) {
                    if voice.active {
                        VoiceBar(voice: voice)
                    } else {
                        Button {
                            guard stage.tapsAllowed, !picking else { return }
                            typing = true
                        } label: {
                            HStack {
                                if draft.isEmpty {
                                    HStack(spacing: 1) {
                                        Image(systemName: "chevron.right")
                                        Capsule().frame(width: 11, height: 4).rotationEffect(.degrees(-12)).offset(y: 3)
                                    }.font(.body.bold()).foregroundStyle(.secondary)
                                } else {
                                    Text(verbatim: draft).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.leading, 18)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: draft.isEmpty ? L("按住，接着说") : draft))
                        .accessibilityIdentifier("page.bar.text")
                    }
                    MicButton(model: model, voice: voice, cursor: {
                        let end = model.conversation.draft.count
                        return (end, end)
                    })
                    .padding(.trailing, 4).allowsHitTesting(!picking).barButton()
                }
                .frame(minHeight: 50)
                .glassEffect(.regular, in: .capsule)
                if let rec {
                    TurnDisc(model: model, rec: rec).barButton()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }
}

struct OtherDiscs: View {
    let model: AppModel
    let limit: Int

    private struct Light: Identifiable {
        let item: DeskItem
        let name: String
        let ring: AgentDisc.Ring
        nonisolated var id: String { item.key }
    }

    private var lights: [Light] {
        let board = model.home
        let key = model.openItem?.key
        var result: [Light] = []
        for ask in board.asks where ask.id != key {
            result.append(Light(item: ask.item, name: ask.name, ring: .ask))
            if result.count == limit { return result }
        }
        for thing in board.things where thing.fresh && thing.top.key != key {
            result.append(Light(item: thing.top, name: thing.name, ring: .fresh))
            if result.count == limit { break }
        }
        return result
    }

    var body: some View {
        ForEach(Array(lights.enumerated()), id: \.element.id) { index, light in
            let label = light.ring == .ask ? LF("%@，等你回答", light.name) : LF("%@，做完了，还没看", light.name)
            Button { model.open(light.item) } label: {
                AgentDisc(app: light.item.app, size: 34, ring: light.ring, onBlack: false)
                    .frame(width: 44, height: Look.barRow)
                    .contentShape(Rectangle())
            }
            .id(index)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("page.other.\(index)")
        }
    }
}
