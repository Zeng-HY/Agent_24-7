import AVFAudio
import Combine
import SwiftUI
import TeleplyModel
import TeleplyState
import UIKit

/// The dimmed page with the bright hole, the card with the words, the strip of assistants and the small menu.
struct HoldLayer: View {
    let model: AppModel
    @Environment(HoldStage.self) private var stage
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = model.screen == .reading ? first("the root") : 0
        surface
            .background { FingerWatch(stage: stage).allowsHitTesting(false).accessibilityHidden(true) }
            .onAppear {
                stage.model = model
                stage.active = scenePhase == .active
                model.sayBox.touched = { [weak stage] in stage?.touched == true }
                if LaunchOptions.unhurried { model.sayBox.stay = 12_000 }
            }
            .onDisappear {
                stage.active = false
                stage.reset()
                stage.model = nil
                stage.keyboard = false
                model.sayBox.touched = { false }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in stage.keyboard = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in stage.keyboard = false }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                stage.dismiss()
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notice in
                guard let type = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      type == AVAudioSession.InterruptionType.began.rawValue else { return }
                stage.dismiss()
            }
            // Only what was begun on another page, however late this comes.
            .onChange(of: HoldPage(model)) { old, new in first("the hold is told"); told("hold \(old) \(new)", nil, nil); if stage.held?.page != HoldPage(model) { stage.dismiss() } }
            .task(id: model.device?.id) { await stage.ears.check(model) }
            .onChange(of: model.device?.id) { stage.reset() }
            .onChange(of: model.scope) {
                stage.reset()
                Task { await stage.ears.check(model) }
            }
            .onChange(of: model.account?.email) { stage.reset() }
            .onChange(of: model.cloudVoiceAvailable) { Task { await stage.ears.check(model) } }
            .onChange(of: scenePhase) {
                stage.active = scenePhase == .active
                if !stage.active { stage.dismiss() }
                if scenePhase == .active && stage.ears.route != nil { stage.ears.refresh(model) }
            }
    }

    // Read safe bounds before expanding the shade. The demo banner can leave the overlay's origin below the window's.
    private var surface: some View {
        GeometryReader { outer in
            let safe = safeFrame(outer)
            GeometryReader { proxy in
                let window = proxy.frame(in: .global)
                ZStack {
                    if let held = stage.held {
                        HoldOverlay(stage: stage, held: held, window: window, safe: safe)
                            .transition(.opacity)
                    }
                }
                .frame(width: window.width, height: window.height)
                .onChange(of: [window, safe], initial: true) { stage.resize(window: window, safe: safe) }
                .animation(.easeOut(duration: stage.held == nil ? 0.12 : 0.16), value: stage.held != nil)
            }
            .ignoresSafeArea()
        }
        .allowsHitTesting(stage.held != nil)
    }

    private func safeFrame(_ proxy: GeometryProxy) -> CGRect {
        let frame = proxy.frame(in: .global)
        let edges = proxy.safeAreaInsets
        return CGRect(x: frame.minX + edges.leading, y: frame.minY + edges.top,
                      width: max(0, frame.width - edges.leading - edges.trailing),
                      height: max(0, frame.height - edges.top - edges.bottom))
    }
}

private struct HoldOverlay: View {
    let stage: HoldStage
    let held: Held
    let window: CGRect
    let safe: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack(alignment: .topLeading) {
            shade
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { _ in
                    guard held.phase != .speaking, stage.held?.token == held.token else { return }
                    stage.dismiss()
                })
                .accessibilityHidden(true)
            if held.phase == .menu {
                HoldMenu(stage: stage, held: held, safe: safe, window: window, close: stage.dismiss)
                    .transition(appearance)
            } else {
                speaking(stage.plan(for: held))
                    .allowsHitTesting(false)
                    .transition(appearance)
            }
        }
        .frame(width: window.width, height: window.height)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .onChange(of: held.phase == .waiting ? stage.heard : "") { stage.heardWhileWaiting() }
        .animation(.easeOut(duration: 0.16), value: held.phase)
    }

    private var appearance: AnyTransition {
        reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }

    private var shade: some View {
        let frame = held.frame.offsetBy(dx: -window.minX, dy: -window.minY)
        let scale: CGFloat = held.target.isBar && stage.holding == held.target.id ? 0.975 : 1
        let hole = frame.insetBy(dx: frame.width * (1 - scale) / 2, dy: frame.height * (1 - scale) / 2)
        let radius = held.target.radius * scale
        var path = Path(CGRect(origin: .zero, size: window.size))
        path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius))
        return path.fill(Look.shade, style: FillStyle(eoFill: true))
            .frame(width: window.width, height: window.height)
            .clipped()
    }

    private func speaking(_ plan: HoldPlan) -> some View {
        ZStack(alignment: .topLeading) {
            HoldCard(stage: stage, held: held, limit: plan.card.height)
                .frame(width: plan.card.width, height: plan.card.height, alignment: plan.above ? .bottom : .top)
                .offset(x: plan.card.minX - window.minX, y: plan.card.minY - window.minY)
            HoldStrip(held: held, plan: plan)
                .offset(x: plan.strip.minX - window.minX, y: plan.strip.minY - window.minY)
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
    }
}

private struct HoldCard: View {
    let stage: HoldStage
    let held: Held
    let limit: CGFloat
    @ScaledMetric(relativeTo: .body) private var large: CGFloat = 21
    @ScaledMetric(relativeTo: .body) private var small: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var caption: CGFloat = 15

    var body: some View {
        let words = stage.heard
        let waiting = held.phase == .waiting
        let text = waiting ? L("正在认字") : held.message ?? (words.isEmpty ? L("说吧") : words)
        let footer = max(26, ceil(caption * 1.3))
        let inset = min(18, max(0, floor((limit - 9 - footer - small * 1.4) / 2)))
        let available = max(0, limit - inset * 2 - 9 - footer)
        let compact = text.count > 90 || large * 1.4 > available
        let line = (compact ? small : large) * 1.4
        let height = min(available, max(1, floor(available / line)) * line)
        return VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: text)
                .scaledFont(compact ? 17 : 21, lineHeight: 1.4)
                .foregroundStyle(words.isEmpty && held.message == nil ? Look.onBlackDim : Look.onBlack)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: height, alignment: .bottomLeading)
                .clipped()
            HStack(spacing: 10) {
                HoldWave(levels: stage.levels)
                Spacer(minLength: 0)
                Text(verbatim: waiting ? "" : hint)
                    .scaledFont(15, .semibold, relativeTo: .subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .layoutPriority(1)
            }
            .frame(height: footer)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, inset)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Look.onBlack)
        .background { HoldBlack(radius: Look.barRadius) }
        .opacity(held.choice == .drop ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityIdentifier("hold.card")
    }

    private var hint: String {
        switch held.choice {
        case .drop: return L("松手，不发")
        case .type: return L("松手，改成打字")
        case .app(let app) where app != held.target.what?.app:
            return LF("松手，交给 %@", Labels.sourceName(app))
        default:
            if held.message != nil { return held.denied ? "" : L("松手，改成打字") }
            if held.target.heard != nil { return L("松手就找") }
            return held.target.what?.item == nil ? L("松手，开一件新的") : L("松手就发")
        }
    }
}

private struct HoldBlack: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        shape.fill(Look.black)
            .overlay { shape.strokeBorder(Look.blackEdge, lineWidth: 1) }
            .shadow(color: Look.black.opacity(0.32), radius: 20, y: 12)
    }
}

private struct HoldWave: View {
    let levels: [Float]

    var body: some View {
        let samples = Array(levels.suffix(26))
        return GeometryReader { proxy in
            let step = proxy.size.width / 26
            HStack(spacing: 0) {
                ForEach(0..<26, id: \.self) { index in
                    let slot = index + samples.count - 26
                    let level: CGFloat = slot < 0 ? 0 : min(1, CGFloat(samples[slot]))
                    Capsule()
                        .fill(Look.onBlack.opacity(0.75))
                        .frame(width: min(3, step * 0.55), height: max(4, level * 26))
                        .frame(width: step, height: 26)
                }
            }
        }
        .frame(minWidth: 46, maxWidth: 156, minHeight: 26, maxHeight: 26)
        .accessibilityHidden(true)
    }
}

private struct HoldStrip: View {
    let held: Held
    let plan: HoldPlan
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack(alignment: .topLeading) {
            HoldBlack(radius: 32)
            ForEach(plan.slots.indices, id: \.self) { index in
                let frame = plan.slots[index]
                let choice = held.choices[index]
                let selected = choice == held.choice
                let scale: CGFloat = selected && !reduce ? 1.34 : 1
                mark(choice, selected: selected)
                    .scaleEffect(x: scale, y: scale)
                    .offset(y: selected && !reduce ? -9 : 0)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX - plan.strip.minX)
                    .zIndex(selected ? 1 : 0)
                    .animation(.easeOut(duration: 0.16), value: selected)
            }
        }
        .frame(width: plan.strip.width, height: plan.strip.height)
    }

    private func mark(_ choice: Held.Choice, selected: Bool) -> some View {
        let own = held.target.what.map { choice == .app($0.app) } ?? false
        return ZStack {
            Circle().fill(Look.buttonHeld.opacity(selected ? 1 : 0))
            if own { Circle().strokeBorder(Look.onBlack.opacity(0.4), lineWidth: 2) }
            switch choice {
            case .drop:
                Image(systemName: "xmark").resizable().scaledToFit().frame(width: 18, height: 18)
                    .foregroundStyle(selected ? Look.danger : Look.onBlackDim)
            case .type:
                Image(systemName: "keyboard").resizable().scaledToFit().frame(width: 23, height: 23)
                    .foregroundStyle(Look.onBlackDim)
            case .app(let app):
                SourceMark(app: app, size: 25, color: Look.markOnBlack(app))
            }
        }
        .frame(width: 46, height: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label(choice)))
        .accessibilityIdentifier(identifier(choice))
    }

    private func identifier(_ choice: Held.Choice) -> String {
        switch choice {
        case .drop: return "hold.x"
        case .type: return "hold.keyboard"
        case .app(let app): return "hold.app." + app
        }
    }

    private func label(_ choice: Held.Choice) -> String {
        switch choice {
        case .drop: return L("不发")
        case .type: return L("松手，改成打字")
        case .app(let app): return Labels.sourceName(app)
        }
    }
}

private struct HoldMenu: View {
    let stage: HoldStage
    let held: Held
    let safe: CGRect
    let window: CGRect
    let close: () -> Void
    @State private var born = Date()

    var body: some View {
        let actions = held.target.actions
        let ordered = actions.filter { !$0.danger } + actions.filter { $0.danger }
        let rect = bounds(count: ordered.count)
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(ordered) { action in row(action) }
            }
            .padding(7)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: rect.width, height: rect.height)
        .background(Look.float)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: Look.black.opacity(0.18), radius: 16, y: 8)
        .offset(x: rect.minX - window.minX, y: rect.minY - window.minY)
    }

    private func bounds(count: Int) -> CGRect {
        let width = min(260, max(0, safe.width - 20))
        let x = min(safe.maxX - width - 10, max(safe.minX + 10, held.frame.minX + 4))
        let height = min(safe.height, 14 + 46 * CGFloat(count))
        let below = held.frame.maxY + 4
        let above = held.frame.minY - height - 4
        let y = below + height <= safe.maxY ? below : above
        return CGRect(x: x, y: min(safe.maxY - height, max(safe.minY, y)), width: width, height: height)
    }

    private func row(_ action: HoldAction) -> some View {
        Button {
            guard stage.held?.token == held.token, stage.stayed, Date().timeIntervalSince(born) > DeskAnswers.deaf else { return }
            action.run()
            close()
        } label: {
            HStack(spacing: 11) {
                Image(systemName: action.symbol).resizable().scaledToFit().frame(width: 18, height: 18)
                Text(verbatim: action.title)
                    .scaledFont(16)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .minimumScaleFactor(0.65)
            }
            .foregroundStyle(action.danger ? Palette.danger : Look.ink)
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hold.menu." + action.id)
    }
}
