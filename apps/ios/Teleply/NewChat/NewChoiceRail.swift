import SwiftUI
import TeleplyModel

/// The permission rail commits on lift. Dragging over a dangerous choice never confirms it.
struct NewChoiceRail: View {
    let label: String
    let names: [String]
    let selected: Int?
    var pending = false
    var preview: (Int?) -> Void = { _ in }
    var confirm: () -> Void = {}
    let choose: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var dragging: Int? = nil
    private var inset: CGFloat { 15 }
    private var thumb: CGFloat { 26 }

    private func position(_ index: Int, width: CGFloat) -> CGFloat {
        inset + max(0, width - 2 * inset) * CGFloat(index) / CGFloat(max(1, names.count - 1))
    }

    private func index(_ x: CGFloat, width: CGFloat) -> Int {
        let fraction = min(1, max(0, (x - inset) / max(1, width - 2 * inset)))
        return Int((fraction * CGFloat(max(0, names.count - 1))).rounded())
    }

    private func scrolls(_ drag: DragGesture.Value) -> Bool {
        abs(drag.translation.height) > 8 && abs(drag.translation.height) > abs(drag.translation.width)
    }

    var body: some View {
        let at = dragging ?? selected
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = position(at ?? 0, width: width)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.15))
                    ForEach(names.indices, id: \.self) { i in
                        Circle().fill(Color.primary.opacity(0.17)).frame(width: 4, height: 4)
                            .offset(x: position(i, width: width) - 2)
                    }
                }
                .frame(height: 30)
                .clipShape(Capsule())
                Circle().fill(pending ? Color.primary : .white)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                    .overlay {
                        if pending {
                            Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(Color(uiColor: .systemBackground))
                        } else if at == nil {
                            Image(systemName: "minus").font(.caption).foregroundStyle(.gray)
                        }
                    }
                    .scaleEffect(dragging != nil && !reduced ? 1.12 : 1)
                    .offset(x: x - thumb / 2)
            }
            .frame(width: width, height: 44, alignment: .leading)
            .animation(reduced ? nil : Gilt.motion, value: at)
            .contentShape(Rectangle())
            // Beside the panel's own scrolling: a finger that goes up or down moves the panel and chooses nothing.
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { value, state, _ in
                    state = pending || scrolls(value) ? nil : index(value.location.x, width: width)
                }
                .onEnded { value in
                    if !pending, !scrolls(value) { choose(index(value.location.x, width: width)) }
                })
            .onChange(of: dragging) { preview(dragging) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(selected.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? L("默认")))
            .accessibilityAdjustableAction { direction in
                let target = (selected ?? -1) + (direction == .increment ? 1 : -1)
                if names.indices.contains(target) { choose(target) }
            }
            // Given from outside it would take the place of the button's own.
            .accessibilityIdentifier("new.permission")
            .overlay(alignment: .leading) {
                if pending {
                    Button(action: confirm) { Color.clear.frame(width: 44, height: 44).contentShape(Circle()) }
                        .buttonStyle(.plain).offset(x: x - 22)
                        .accessibilityLabel(Text("确认选择此权限"))
                        .accessibilityIdentifier("new.permission.confirm")
                }
            }
        }
        .frame(height: 44)
    }
}

/// One coordinate system for the drawing, the touches and the snapping: 0 … 1 along the track, the knob's middle half a track's
/// height inside either end.
private struct RailScale {
    let width: CGFloat
    let count: Int
    static let knob: CGFloat = 44
    static let track: CGFloat = 36

    private var span: CGFloat { max(1, width - Self.track) }

    func place(_ index: Int) -> CGFloat { CGFloat(index) / CGFloat(max(1, count - 1)) }
    func middle(_ value: CGFloat) -> CGFloat { Self.track / 2 + value * span }

    /// A finger that takes hold of the knob keeps its distance to the middle; anywhere else the knob comes to the finger.
    func value(start: CGFloat, x: CGFloat, selected: Int?, tap: Bool) -> CGFloat {
        let away = start - middle(place(selected ?? 0))
        let grab = !tap && selected != nil && abs(away) <= Self.knob / 2 ? away : 0
        return min(1, max(0, (x - grab - Self.track / 2) / span))
    }

    func index(_ value: CGFloat) -> Int { Int((value * CGFloat(max(0, count - 1))).rounded()) }
}

struct RailFastButton: View {
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? Look.solid(0x38270D) : HomeInk.dim)
                .frame(width: 36, height: 36)
                .background {
                    if active { Circle().fill(Gilt.gold) }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct ChampagneRail: View {
    let label: String
    let names: [String]
    let selected: Int?
    /// From this stop on the bar is at its top: the highest level, and 一直做 behind it.
    let peak: Int
    let fast: Bool
    let goal: Bool
    var pending = false
    var confirm: () -> Void = {}
    /// Follows the knob for the haze of the main page; nil elsewhere.
    var pull: GoldPull? = nil
    let preview: (Int?) -> Void
    let choose: (Int) -> Void

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct Touch {
        var down = false
        var vertical = false
        var value: CGFloat?
    }
    @GestureState private var touch = Touch()

    var body: some View {
        GeometryReader { proxy in
            let scale = RailScale(width: proxy.size.width, count: names.count)
            let stop = selected.flatMap { names.indices.contains($0) ? $0 : nil }
            let value = touch.value ?? scale.place(stop ?? 0)
            let tracking = touch.value.map(scale.index)
            let live = tracking ?? stop
            let name = live.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? L("默认")
            GoldFace(value: value, width: scale.width, stops: names.count, peak: peak, fast: fast, goal: goal,
                     held: touch.down && !touch.vertical, pending: pending, known: live != nil)
                .animation(reduced || touch.value != nil ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.28), value: value)
                .contentShape(Rectangle())
                .simultaneousGesture(slide(scale, origin: proxy.frame(in: .global).minX))
                .onChange(of: tracking) { preview(tracking) }
                .onChange(of: value, initial: true) { pull?.value = value }
                .onChange(of: touch.value != nil) { pull?.held = touch.value != nil }
                .onChange(of: touch.down) {
                    if !touch.down { pull?.touched = false }
                }
                .onDisappear {
                    preview(nil)
                    pull?.held = false
                    pull?.touched = false
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityValue(Text(verbatim: name + (pending ? L("，再点一次") : "")))
                .accessibilityAdjustableAction { direction in
                    let target = (stop ?? -1) + (direction == .increment ? 1 : -1)
                    if enabled, names.indices.contains(target) { choose(target) }
                }
        }
        .frame(height: 48)
    }

    // Measure intent in screen space so a vertical scroll moving the rail cannot look like a tap.
    private func slide(_ scale: RailScale, origin: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touch) { drag, state, transaction in
                guard enabled else { return }
                if !state.down {
                    state.down = true
                    pull?.touched = true
                }
                guard !pending, !state.vertical else { return }
                let dx = abs(drag.translation.width)
                let dy = abs(drag.translation.height)
                if state.value == nil {
                    if dy > 4 && dy > dx { state.vertical = true; return }
                    guard dx > 4 else { return }
                }
                transaction.disablesAnimations = true
                state.value = scale.value(start: drag.startLocation.x - origin, x: drag.location.x - origin,
                                          selected: selected, tap: false)
            }
            .onEnded { drag in
                guard enabled, !touch.vertical else { return }
                let dx = abs(drag.translation.width)
                let dy = abs(drag.translation.height)
                let tap = dx <= 4 && dy <= 4
                guard tap || dx >= dy || touch.value != nil else { return }
                if pending, tap, let selected,
                   abs(drag.startLocation.x - origin - scale.middle(scale.place(selected))) <= RailScale.knob / 2 {
                    confirm()
                    return
                }
                let end = scale.value(start: drag.startLocation.x - origin, x: drag.location.x - origin,
                                      selected: selected, tap: tap)
                let target = scale.index(end)
                if target != selected, names.indices.contains(target) { choose(target) }
            }
    }
}
