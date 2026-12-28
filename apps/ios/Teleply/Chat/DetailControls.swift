import SwiftUI
import TeleplyModel
import TeleplyState

/// Menus are keyed by conversation. A change of model can also change the available scales.
struct DetailControls: View {
    let model: AppModel
    let rec: DeskRecord
    let owner: Int
    @State private var effortPreview: String?
    @Environment(PageConfirmation.self) private var confirmation

    var body: some View {
        let choices = model.desk.menus[rec.key]
        let here = choices?.models.first { $0.value == rec.pick("model")?.value }
        let speed = rec.pick("speed")?.value ?? DeskChoices.plainSpeed
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                // The system measures a menu's words only once: with a longer level, a short model name broke into two lines.
                // The same words underneath, never seen, keep the width right.
                words.padding(.trailing, 4).hidden().overlay {
                    Menu {
                        ForEach(choices?.models ?? []) { option in
                            Button {
                                guard option.value != here?.value else { return }
                                choose(DeskChoices.whole(option, effort: rec.pick("effort")?.value, speed: speed))
                            } label: {
                                if option.value == here?.value { Label(option.label, systemImage: "checkmark") }
                                else { Text(verbatim: option.label) }
                            }
                        }
                    } label: {
                        words.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(choices?.models.isEmpty != false)
                    .accessibilityIdentifier("page.model")
                }
                Spacer(minLength: 0)
                if let here, here.speeds.count > 1 {
                    speeds(here.speeds, speed)
                }
            }
            if let here, here.efforts.count > 1, let effort = rec.pick("effort") {
                ChoiceTrack(values: here.efforts, current: effort, gold: true,
                            fast: speed != DeskChoices.plainSpeed && here.speeds.contains { $0.value == speed },
                            preview: { effortPreview = $0 }) { value, confirmed in
                    choose(["effort": DeskPick(value.value, value.label)], confirmed: confirmed)
                }
                .id(here.value)
            }
            if let permission = rec.pick("permission") {
                ChoiceTrack(values: choices?.permissions ?? [], current: permission, gold: false, fast: false) { value, confirmed in
                    choose(["permission": DeskPick(value.value, value.label)], confirmed: confirmed)
                }
                .disabled(model.desk.clicks.picked[rec.key]?["permission"] != nil || rec.cards.contains { !$0.sending.isEmpty })
            }
        }
        .disabled(model.desk.down)
        .onChange(of: rec.pick("model")?.value) { model.desk.askChoices(rec.key, fresh: true) }
        .onChange(of: model.desk.down) { confirmation.clear() }
    }

    private var words: some View {
        HStack {
            Label(rec.pick("model")?.label ?? L("模型"), systemImage: "cpu")
            if let effort = rec.pick("effort") { Text(verbatim: effortPreview ?? effort.label).bold() }
        }
        .frame(minHeight: 44).multilineTextAlignment(.leading)
    }

    @ViewBuilder private func speeds(_ values: [DeskValue], _ current: String) -> some View {
        if values.count == 2, let next = values.first(where: { $0.value != current }),
           let quick = values.first(where: { $0.value != DeskChoices.plainSpeed }) {
            RailFastButton(label: quick.label, active: current == quick.value) {
                choose(["speed": DeskPick(next.value, next.label)])
            }
        } else {
            Menu {
                ForEach(values) { value in
                    Button(value.label) { choose(["speed": DeskPick(value.value, value.label)]) }
                }
            } label: { Image(systemName: "bolt").frame(width: 44, height: 44) }
            .accessibilityLabel(Text("速度"))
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

private struct ChoiceTrack: View {
    let values: [DeskValue]
    let current: DeskPick
    let gold: Bool
    let fast: Bool
    var preview: (String?) -> Void = { _ in }
    let select: (DeskValue, Bool) -> Void
    @Environment(PageConfirmation.self) private var confirmation
    @Environment(\.dynamicTypeSize) private var size
    @State private var id = UUID()
    @State private var dragging: Int?
    @State private var pending: DeskValue?
    @State private var trackFrame = CGRect.zero

    private var index: Int? { values.firstIndex { $0.value == current.value } }
    private var armed: DeskValue? { confirmation.matches(id) ? pending : nil }
    private var displayed: Int? {
        if let dragging, values.indices.contains(dragging) { return dragging }
        if let armed { return values.firstIndex(of: armed) }
        return index
    }
    private var label: String { displayed.map { values[$0].label } ?? current.label }
    private var title: String { gold ? L("推理") : L("权限") }

    var body: some View {
        Group {
            if gold {
                let value = dragging.map { values.indices.contains($0) ? values[$0].value : current.value } ?? current.value
                ChampagneRail(label: title, names: values.map(\.label), selected: armed == nil ? index : displayed,
                              peak: max(0, (values.lastIndex { $0.value != "persistent" } ?? 0)), fast: fast, goal: value == "persistent",
                              pending: armed != nil, confirm: confirm, preview: { target in
                    dragging = target
                    preview(target.flatMap { values.indices.contains($0) ? values[$0].label : nil })
                }, choose: pick)
                .id(values.map(\.value))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    trackFrame = $0
                    confirmation.move(id, to: $0)
                }
                .accessibilityAction { confirm() }
                .accessibilityHint(Text(verbatim: armed?.hint ?? ""))
                .accessibilityIdentifier("page.effort")
            } else {
                let stack = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                stack {
                    Label(label, systemImage: "shield")
                        .foregroundStyle(armed != nil ? Color.red : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if values.count > 1 {
                        track.frame(maxWidth: size.isAccessibilitySize ? .infinity : 118)
                    }
                }
            }
        }
        .onChange(of: values) { reset() }
        .onChange(of: current) { reset() }
        .onDisappear { reset() }
    }

    private var track: some View {
        GeometryReader { proxy in
            let diameter: CGFloat = 26
            let width = max(1, proxy.size.width - diameter)
            let offset = width * CGFloat(displayed ?? 0) / CGFloat(max(1, values.count - 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.16)).frame(height: 30)
                HStack(spacing: 0) {
                    ForEach(values.indices, id: \.self) { i in
                        if i > 0 { Spacer(minLength: 0) }
                        Circle().fill(.primary.opacity(0.19)).frame(width: 4, height: 4)
                    }
                }.padding(.horizontal, diameter / 2 - 2)
                if displayed != nil {
                    Circle().fill(armed == nil ? Color.white : .black)
                        .overlay {
                            if armed != nil { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) }
                        }
                        .frame(width: diameter, height: diameter)
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        .offset(x: offset)
                }
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if armed == nil { dragging = position(drag.location.x, diameter, width) }
                }
                .onEnded { drag in
                    let x = drag.location.x
                    if armed != nil, abs(drag.startLocation.x - (offset + diameter / 2)) <= 22,
                       abs(x - drag.startLocation.x) < 8 {
                        confirm()
                    } else {
                        pick(position(x, diameter, width))
                    }
                    dragging = nil
                })
        }
        .frame(height: 44)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            trackFrame = $0
            confirmation.move(id, to: $0)
        }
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

    private func position(_ x: CGFloat, _ diameter: CGFloat, _ width: CGFloat) -> Int {
        let part = min(1, max(0, (x - diameter / 2) / width))
        return Int((part * CGFloat(values.count - 1)).rounded())
    }

    private func pick(_ new: Int) {
        reset()
        guard values.indices.contains(new), new != index else { return }
        let choice = values[new]
        if choice.danger {
            pending = choice
            confirmation.arm(id, inside: trackFrame)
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
