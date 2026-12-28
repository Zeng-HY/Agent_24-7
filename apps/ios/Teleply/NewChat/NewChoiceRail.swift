import SwiftUI
import TeleplyModel

/// Discrete rails share touch geometry and VoiceOver stepping. The permission rail only
/// commits on lift, so dragging over a dangerous choice never confirms it.
struct NewChoiceRail: View {
    let label: String
    let names: [String]
    let selected: Int?
    var gold = false
    var ultra = false
    var fast = false
    var goal = false
    var pending = false
    var preview: (Int?) -> Void = { _ in }
    var confirm: () -> Void = {}
    let choose: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @GestureState private var dragging: Int? = nil
    private var inset: CGFloat { gold ? 18 : 15 }
    private var thumb: CGFloat { gold ? 44 : 26 }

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
                    if gold, at != nil {
                        NewGoldFlow(intensity: Double((at ?? 0) + 1) / Double(max(names.count, 1)),
                                    ultra: ultra, fast: fast, paused: reduced || phase != .active)
                            .frame(width: at == names.count - 1 ? width : x)
                    }
                    ForEach(names.indices, id: \.self) { i in
                        Circle().fill(Color.primary.opacity(0.17)).frame(width: 4, height: 4)
                            .offset(x: position(i, width: width) - 2)
                    }
                }
                .frame(height: gold ? 36 : 30)
                .clipShape(Capsule())
                Circle().fill(pending ? Color.primary : .white)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.20), radius: 4, y: 2)
                    .overlay {
                        if pending {
                            Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(Color(uiColor: .systemBackground))
                        } else if goal {
                            Image(systemName: "infinity").font(.body.bold()).foregroundStyle(.black)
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
                    if !pending && (target != selected || !gold) { choose(target) }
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

/// Isolate the animation clock from the composer and its system pickers.
private struct NewGoldFlow: View {
    let intensity: Double
    let ultra: Bool
    let fast: Bool
    let paused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { tick in
            let time = paused ? 0 : tick.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let track = Path(CGRect(origin: .zero, size: size))
                context.fill(track, with: .linearGradient(Gradient(colors: [Gilt.gold, Gilt.gold, Color(red: 0.85, green: 0.59, blue: 0.13)]),
                                                          startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                for i in 0..<Int(12 + intensity * 60) {
                    let seed = Double(i)
                    let rate = (fast ? 0.65 : 0.21) * (1 + Double(i % 7) * 0.06)
                    let travel = (time * rate + seed * 0.618).truncatingRemainder(dividingBy: 1)
                    let pulse = ultra ? pow(max(0, cos((travel - time * 0.82) * 12.56)), 3) : 0
                    let x = size.width * CGFloat(travel)
                    let y = size.height * CGFloat((seed * 0.371).truncatingRemainder(dividingBy: 1))
                    let length = CGFloat(fast ? 5 + i % 15 : 2)
                    let dot = CGRect(x: x - length, y: y, width: length, height: i.isMultiple(of: 3) ? 1 : 1.8)
                    context.fill(Path(roundedRect: dot, cornerRadius: 1), with: .color(.white.opacity(0.35 + pulse * 0.65)))
                    if pulse > 0.05 {
                        let halo = CGRect(x: x - 5, y: y - 5, width: 10, height: 10)
                        context.fill(Path(ellipseIn: halo), with: .color(.white.opacity(pulse * 0.23)))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
