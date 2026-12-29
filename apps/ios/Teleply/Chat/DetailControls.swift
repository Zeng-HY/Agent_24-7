import SwiftUI
import TeleplyModel
import TeleplyState

/// How the conversation works: its model, which unfolds the others, how deep it thinks, and what it may do by itself. The choices
/// are this conversation's own; another model can bring other levels.
struct DetailControls: View {
    let model: AppModel
    let rec: DeskRecord
    let owner: Int
    let rails: RailPlaces
    @State private var preview: String?
    @State private var choosing = false
    @Environment(PageConfirmation.self) private var confirmation
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let choices = model.desk.menus[rec.key]
        let models = choices?.models ?? []
        let here = models.first { $0.value == rec.pick("model")?.value }
        let speed = rec.pick("speed")?.value ?? DeskChoices.plainSpeed
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button { withAnimation(still ? nil : .goldEase(0.28)) { choosing.toggle() } } label: {
                    WindowLine { StarsIcon(size: 22) } words: {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text(verbatim: rec.pick("model")?.label ?? L("模型")).multilineTextAlignment(.leading)
                            // A long name of a model breaks before its level does.
                            if let effort = rec.pick("effort") {
                                Text(verbatim: preview ?? effort.label).fontWeight(.semibold).fixedSize()
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                // Not disabled while the computer's list is still on its way: that would only make the line pale for a moment.
                .buttonStyle(PressScaleStyle(scale: 0.98))
                .allowsHitTesting(!models.isEmpty)
                .accessibilityValue(Text(verbatim: models.isEmpty ? "" : L(choosing ? "已展开" : "已折叠")))
                .accessibilityIdentifier("page.model")
                fast(here?.speeds ?? [], speed).padding(.trailing, -5)
            }
            if choosing {
                ForEach(models) { option in
                    line(option, chosen: option.value == here?.value) {
                        withAnimation(still ? nil : .goldEase(0.28)) { choosing = false }
                        guard option.value != here?.value else { return }
                        choose(DeskChoices.whole(option, effort: rec.pick("effort")?.value, speed: speed))
                    }
                }
                .transition(.opacity)
            }
            if let here, here.efforts.count > 1, let effort = rec.pick("effort") {
                ChoiceTrack(values: here.efforts, current: effort, gold: true,
                            fast: speed != DeskChoices.plainSpeed && here.speeds.contains { $0.value == speed },
                            preview: { preview = $0 }, moved: { rails.level = $0 }) { value, confirmed in
                    choose(["effort": DeskPick(value.value, value.label)], confirmed: confirmed)
                }
                .id(here.value)
                .padding(.top, 2).padding(.bottom, 4)
                .transition(.opacity)
            }
            if let permission = rec.pick("permission") {
                ChoiceTrack(values: choices?.permissions ?? [], current: permission, gold: false, fast: false,
                            moved: { rails.permission = $0 }) { value, confirmed in
                    choose(["permission": DeskPick(value.value, value.label)], confirmed: confirmed)
                }
                .disabled(model.desk.clicks.picked[rec.key]?["permission"] != nil || rec.cards.contains { !$0.sending.isEmpty })
            }
        }
        .animation(still ? nil : .goldEase(0.28), value: here == nil)
        .disabled(model.desk.down || rec.unverified || rec.stopUnconfirmed)
        .onChange(of: rec.pick("model")?.value) { model.desk.askChoices(rec.key, fresh: true) }
        // A computer that did not answer the first time is asked again when the window opens, and as soon as it is back.
        .onAppear { model.desk.askChoices(rec.key) }
        .onChange(of: model.desk.down) { _, down in
            confirmation.clear()
            if !down { model.desk.askChoices(rec.key, fresh: true) }
        }
        .onChange(of: models.isEmpty) { if models.isEmpty { choosing = false } }
    }

    private func line(_ option: DeskModel, chosen: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(verbatim: option.label).scaledFont(16, chosen ? .semibold : .regular).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if chosen {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).frame(width: 18)
                }
            }
            .padding(.leading, 34)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: option.label))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("page.model." + option.value)
    }

    /// The lightning: a tap where there are two speeds, a menu where there are more. Until the computer has said which there are,
    /// it only shows a conversation that is fast.
    @ViewBuilder private func fast(_ values: [DeskValue], _ current: String) -> some View {
        if values.count == 2, let next = values.first(where: { $0.value != current }),
           let quick = values.first(where: { $0.value != DeskChoices.plainSpeed }) {
            RailFastButton(label: quick.label, active: current == quick.value) {
                choose(["speed": DeskPick(next.value, next.label)])
            }
            .accessibilityIdentifier("page.fast")
        } else if values.count > 2 {
            Menu {
                ForEach(values) { value in
                    Button {
                        choose(["speed": DeskPick(value.value, value.label)])
                    } label: {
                        if value.value == current { Label(value.label, systemImage: "checkmark") } else { Text(verbatim: value.label) }
                    }
                }
            } label: {
                Image(systemName: "bolt.fill").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(current == DeskChoices.plainSpeed ? HomeInk.dim : Gilt.gold)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(Text("速度"))
            .accessibilityIdentifier("page.fast")
        } else if current != DeskChoices.plainSpeed {
            RailFastButton(label: rec.pick("speed")?.label ?? "Fast", active: true) {}.allowsHitTesting(false)
        }
    }

    private func choose(_ picks: [String: DeskPick], confirmed: Bool = false) {
        confirmation.clear()
        let menu = model.desk.menus[rec.key]
        model.deskAction(owner) { desk in
            guard let live = desk.record(of: model.conversation.key), live.key == rec.key, !desk.down,
                  menu == desk.menus[rec.key], live.pick("model") == rec.pick("model"),
                  live.pick("permission") == rec.pick("permission") else { return DeskOutcome(false) }
            return await desk.set(rec.key, picks, confirmed: confirmed).value
        }
    }
}

/// One of the two sliders of the window: the gold bar of the levels, or the small one of what it may do by itself, with the chosen
/// words beside it. A dangerous choice waits for a second tap.
private struct ChoiceTrack: View {
    let values: [DeskValue]
    let current: DeskPick
    let gold: Bool
    let fast: Bool
    var preview: (String?) -> Void = { _ in }
    /// Where the slider stands on the screen now; null once it has gone.
    let moved: (CGRect) -> Void
    let select: (DeskValue, Bool) -> Void
    @Environment(PageConfirmation.self) private var confirmation
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var id = UUID()
    @State private var dragging: Int?
    @GestureState private var sliding: Int?
    @State private var pending: DeskValue?
    @State private var place = CGRect.zero

    private static let inset: CGFloat = 15
    private static let knob: CGFloat = 26

    private var index: Int? { values.firstIndex { $0.value == current.value } }
    private var armed: DeskValue? { confirmation.matches(id) ? pending : nil }
    private var displayed: Int? {
        if let live = dragging ?? sliding, values.indices.contains(live) { return live }
        if let armed { return values.firstIndex(of: armed) }
        return index
    }
    private var label: String { displayed.map { values[$0].label } ?? current.label }
    private var title: String { gold ? L("推理") : L("权限") }

    var body: some View {
        Group {
            if gold { level } else { permission }
        }
        .onChange(of: values) { reset() }
        .onChange(of: current) { reset() }
        .onDisappear {
            reset()
            moved(.null)
        }
    }

    private var level: some View {
        let value = dragging.map { values.indices.contains($0) ? values[$0].value : current.value } ?? current.value
        return ChampagneRail(label: title, names: values.map(\.label), selected: armed == nil ? index : displayed,
                             peak: max(0, (values.lastIndex { $0.value != "persistent" } ?? 0)), fast: fast, goal: value == "persistent",
                             pending: armed != nil, confirm: confirm, preview: { target in
            dragging = target
            preview(target.flatMap { values.indices.contains($0) ? values[$0].label : nil })
        }, choose: pick)
        .id(values.map(\.value))
        .modifier(Placed(moved: stands))
        .accessibilityAction { confirm() }
        .accessibilityHint(Text(verbatim: armed?.hint ?? ""))
        .accessibilityIdentifier("page.effort")
    }

    private var permission: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                WindowLine("shield") {
                    Text(verbatim: label).multilineTextAlignment(.leading).foregroundStyle(armed == nil ? HomeInk.text : Palette.danger)
                }
                if values.count > 1 { track.frame(width: min(164, CGFloat(values.count) * Self.knob + 6)) }
            }
            if let armed {
                Text(verbatim: armed.hint.isEmpty ? L("确认选择此权限") : armed.hint)
                    .scaledFont(13, relativeTo: .footnote).foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 34).padding(.bottom, 6)
                    .accessibilityHidden(true)
            }
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(HomeInk.track).frame(height: 30)
                ForEach(values.indices, id: \.self) { i in
                    Circle().fill(HomeInk.text.opacity(0.19)).frame(width: 4, height: 4).offset(x: middle(i, width) - 2)
                }
                if let displayed {
                    Circle().fill(armed == nil ? Color.white : .black)
                        .overlay {
                            if armed != nil { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                        }
                        .frame(width: Self.knob, height: Self.knob)
                        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                        .offset(x: middle(displayed, width) - Self.knob / 2)
                }
            }
            .frame(height: 44)
            .animation(still ? nil : .goldEase(0.24), value: displayed)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($sliding) { drag, state, _ in
                    state = armed == nil && !scrolls(drag) ? stop(drag.location.x, width) : nil
                }
                .onEnded { drag in
                    guard !scrolls(drag) else { return }
                    if armed != nil, let displayed, abs(drag.startLocation.x - middle(displayed, width)) <= 22,
                       abs(drag.translation.width) < 8 {
                        confirm()
                    } else {
                        pick(stop(drag.location.x, width))
                    }
                })
        }
        .frame(height: 44)
        .modifier(Placed(moved: stands))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: label + (armed == nil ? "" : L("，再点一次"))))
        .accessibilityAdjustableAction { direction in
            let next = (displayed ?? 0) + (direction == .increment ? 1 : -1)
            if values.indices.contains(next) { pick(next) }
        }
        .accessibilityAction { confirm() }
        .accessibilityHint(Text(verbatim: armed?.hint ?? ""))
        .accessibilityIdentifier("page.permission")
    }

    private func middle(_ stop: Int, _ width: CGFloat) -> CGFloat {
        Self.inset + max(0, width - 2 * Self.inset) * CGFloat(stop) / CGFloat(max(1, values.count - 1))
    }

    private func stop(_ x: CGFloat, _ width: CGFloat) -> Int {
        let part = min(1, max(0, (x - Self.inset) / max(1, width - 2 * Self.inset)))
        return Int((part * CGFloat(values.count - 1)).rounded())
    }

    /// The finger goes up or down: it moves the window's lines, not this knob.
    private func scrolls(_ drag: DragGesture.Value) -> Bool {
        abs(drag.translation.height) > 8 && abs(drag.translation.height) > abs(drag.translation.width)
    }

    private func stands(_ frame: CGRect) {
        place = frame
        confirmation.move(id, to: frame)
        moved(frame)
    }

    private func pick(_ new: Int) {
        reset()
        guard values.indices.contains(new), new != index else { return }
        let choice = values[new]
        if choice.danger {
            pending = choice
            confirmation.arm(id, inside: place)
        } else { select(choice, false) }
    }

    private func confirm() {
        guard let value = armed, values.contains(value) else { return }
        reset()
        select(value, true)
    }

    private func reset() {
        confirmation.clear(id)
        pending = nil
        dragging = nil
        if gold { preview(nil) }
    }
}

private struct Placed: ViewModifier {
    let moved: (CGRect) -> Void
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { moved($0) }
    }
}
