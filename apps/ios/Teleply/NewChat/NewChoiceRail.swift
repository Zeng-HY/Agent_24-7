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
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { value, state, _ in
                    if !pending { state = index(value.location.x, width: width) }
                }
                .onEnded { value in
                    let target = index(value.location.x, width: width)
                    if !pending { choose(target) }
                })
            .onChange(of: dragging) { preview(dragging) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(selected.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? L("默认")))
            .accessibilityAdjustableAction { direction in
                let target = (selected ?? -1) + (direction == .increment ? 1 : -1)
                if names.indices.contains(target) { choose(target) }
            }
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

/// A single coordinate system for layout, touches and snapping on either page.
/// The track ends three points inside the rim of the 42-point thumb.
private struct RailScale {
    let width: CGFloat
    let count: Int
    static let diameter: CGFloat = 42
    static let thickness: CGFloat = 36
    static let inset = (diameter - thickness) / 2

    private var span: CGFloat { max(0, width - Self.diameter) }

    func position(_ index: Int) -> CGFloat {
        span * CGFloat(index) / CGFloat(max(1, count - 1))
    }

    func offset(start: CGFloat, x: CGFloat, selected: Int?, tap: Bool) -> CGFloat {
        let radius = Self.diameter / 2
        let distance = start - radius - position(selected ?? 0)
        let grab = !tap && selected != nil && abs(distance) <= radius ? distance : 0
        return min(span, max(0, x - radius - grab))
    }

    func index(_ offset: CGFloat) -> Int {
        Int((offset / max(span, 1) * CGFloat(max(0, count - 1))).rounded())
    }
}

/// Static highlights stay fixed to the rail as the thumb uncovers the metal.
private struct ChampagneSurface: View {
    var ultra = false

    var body: some View {
        LinearGradient(stops: [
            .init(color: Look.pair(0xC19650, 0xAC813E), location: 0),
            .init(color: Look.pair(0xF0D79E, 0xE3C583), location: 0.09),
            .init(color: Look.pair(0xDCB464, 0xC99D50), location: 0.40),
            .init(color: Look.pair(0xD3A857, 0xBC903F), location: 0.78),
            .init(color: Look.pair(0xAF8038, 0x8D6329), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .overlay {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .white.opacity(0.13), location: 0.23),
                .init(color: .clear, location: 0.49),
                .init(color: .white.opacity(ultra ? 0.32 : 0.11), location: 0.73),
                .init(color: .clear, location: 1)
            ], startPoint: .topLeading, endPoint: UnitPoint(x: 1, y: 1.6))
        }
        .overlay {
            Capsule().inset(by: 1).stroke(
                LinearGradient(colors: [.white.opacity(0.67), .clear, .black.opacity(0.16)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 0.9)
        }
        .clipShape(Capsule())
    }
}

struct RailFastButton: View {
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? Look.solid(0x38270D) : Color.secondary)
                .frame(width: 36, height: 36)
                .background {
                    if active { ChampagneSurface() }
                    else { Circle().fill(Look.pair(0xFAF9F7, 0x363531)) }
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
        var vertical = false
        var offset: CGFloat?
    }
    @GestureState private var touch = Touch()

    var body: some View {
        GeometryReader { proxy in
            let scale = RailScale(width: proxy.size.width, count: names.count)
            let stop = selected.flatMap { names.indices.contains($0) ? $0 : nil }
            let x = touch.offset ?? scale.position(stop ?? 0)
            let tracking = touch.offset.map { scale.index($0) }
            let live = tracking ?? stop
            let value = live.flatMap { names.indices.contains($0) ? names[$0] : nil } ?? L("默认")
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: [Look.pair(0xDDDBD6, 0x30302E), Look.pair(0xECEBE8, 0x42413E)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay {
                        if live != nil {
                            ChampagneSurface(ultra: (live ?? 0) >= peak)
                                .mask(alignment: .leading) {
                                    Rectangle().frame(width: x + RailScale.thickness / 2)
                                }
                        }
                    }
                    .frame(height: RailScale.thickness)
                    .padding(.horizontal, RailScale.inset)
                handle(unknown: live == nil).offset(x: x)
            }
            .frame(width: proxy.size.width, height: 48, alignment: .leading)
            .animation(reduced || tracking != nil ? nil : .easeOut(duration: 0.13), value: x)
            .contentShape(Rectangle())
            .simultaneousGesture(slide(scale, origin: proxy.frame(in: .global).minX))
            .onChange(of: tracking) { preview(tracking) }
            .onDisappear { preview(nil) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(Text(verbatim: value + (pending ? L("，再点一次") : "")))
            .accessibilityAdjustableAction { direction in
                let target = (stop ?? -1) + (direction == .increment ? 1 : -1)
                if enabled, names.indices.contains(target) { choose(target) }
            }
        }
        .frame(height: 48)
    }

    private func handle(unknown: Bool) -> some View {
        Circle()
            .fill(LinearGradient(colors: [.white, Look.solid(0xF4F2ED)], startPoint: .top, endPoint: .bottom))
            .overlay { Circle().strokeBorder(.black.opacity(0.11), lineWidth: 0.65) }
            .overlay {
                if pending {
                    Circle().fill(.black)
                    Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(.white)
                } else if unknown {
                    Image(systemName: "minus").font(.caption).foregroundStyle(.gray)
                } else if goal {
                    Image(systemName: "infinity").font(.body.bold()).foregroundStyle(.black)
                } else if fast {
                    Image(systemName: "bolt.fill").font(.system(size: 14)).foregroundStyle(Look.solid(0x90651F))
                }
            }
            .frame(width: RailScale.diameter, height: RailScale.diameter)
            .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
    }

    // Measure intent in screen space so a vertical scroll moving the rail cannot look like a tap.
    private func slide(_ scale: RailScale, origin: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touch) { drag, state, transaction in
                guard enabled, !pending, !state.vertical else { return }
                let dx = abs(drag.translation.width)
                let dy = abs(drag.translation.height)
                if state.offset == nil {
                    if dy > 4 && dy > dx { state.vertical = true; return }
                    guard dx > 4 else { return }
                }
                transaction.disablesAnimations = true
                state.offset = scale.offset(start: drag.startLocation.x - origin, x: drag.location.x - origin,
                                            selected: selected, tap: false)
            }
            .onEnded { drag in
                guard enabled, !touch.vertical else { return }
                let dx = abs(drag.translation.width)
                let dy = abs(drag.translation.height)
                let tap = dx <= 4 && dy <= 4
                guard tap || dx >= dy || touch.offset != nil else { return }
                if pending, tap, let selected,
                   abs(drag.startLocation.x - origin - scale.position(selected) - RailScale.diameter / 2) <= 22 {
                    confirm()
                    return
                }
                let end = scale.offset(start: drag.startLocation.x - origin, x: drag.location.x - origin,
                                            selected: selected, tap: tap)
                let target = scale.index(end)
                if target != selected, names.indices.contains(target) { choose(target) }
            }
    }
}
