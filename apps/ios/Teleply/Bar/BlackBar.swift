import SwiftUI
import UIKit
import TeleplyModel
import TeleplyState

/// The row stays within reach even if the whole question would be taller than the window.
struct BlackBar<Top: View, Row: View>: View {
    @ViewBuilder let top: Top
    @ViewBuilder let row: Row
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(BarButtons.self) private var buttons: BarButtons?
    @State private var room = BarRoom()
    @State private var rowHeight = Look.barRow
    @State private var wanted: CGFloat = 0

    private var panelHeight: CGFloat {
        min(wanted, max(0, room.height - rowHeight - room.gap))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.barRadius, style: .continuous)
        VStack(spacing: 0) {
            panel
            row
                .frame(maxWidth: .infinity, minHeight: Look.barRow)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("black.bar")).minY } action: { buttons?.row = $0 }
                .layoutPriority(1)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .foregroundStyle(Look.onBlack)
        .buttonStyle(BarPress())
        .background(Look.black)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Look.blackEdge, lineWidth: 1).allowsHitTesting(false) }
        .contentShape(shape)
        .shadow(color: Look.black.opacity(0.22), radius: 28, y: 10)
        .shadow(color: Look.black.opacity(0.18), radius: 6, y: 2)
        .frame(maxWidth: 560)
        .padding(.horizontal, Look.side)
        .frame(maxWidth: .infinity)
        .padding(.bottom, room.gap)
        .animation(still ? nil : Look.grow, value: panelHeight)
        .background { BarWindow(room: $room).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    private var panel: some View {
        ScrollView {
            VStack(spacing: 0) { top }
                .environment(\.barPanel, true)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wanted = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.never)
        .frame(height: panelHeight, alignment: .bottom)
        .clipped()
    }
}

/// Where the buttons of a bar stand, in the bar's own space ("black.bar"). Nothing is drawn from it, so nothing is observed.
@Observable final class BarButtons {
    private struct Place {
        let frame: CGRect
        let panel: Bool
    }

    @ObservationIgnored private var places: [UUID: Place] = [:]
    /// Where the bottom row begins. A button that has scrolled out of the panel above still has a place, behind the row.
    @ObservationIgnored var row: CGFloat = 0

    func stand(_ id: UUID, _ frame: CGRect?, panel: Bool) { places[id] = frame.map { Place(frame: $0, panel: panel) } }
    func hit(_ point: CGPoint) -> Bool {
        places.values.contains { $0.panel == (point.y < row) && $0.frame.contains(point) }
    }
}

extension EnvironmentValues {
    /// Words of the bar that can be held although a tap does something too: the middle of the row, the question, what was just said.
    @Entry var barWords = false
    /// Above the bottom row, in the part that can scroll.
    @Entry var barPanel = false
}

extension View {
    /// Pressed however long, it stays a button: no hold begins on it.
    func barButton() -> some View { modifier(BarButtonPlace()) }
}

private struct BarButtonPlace: ViewModifier {
    @Environment(BarButtons.self) private var buttons: BarButtons?
    @Environment(\.barWords) private var words
    @Environment(\.barPanel) private var panel
    @State private var id = UUID()
    @State private var last: CGRect?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("black.bar")) } action: {
                last = $0
                buttons?.stand(id, words ? nil : $0, panel: panel)
            }
            // Back from a file's page it stands where it stood, and nothing above tells the place again.
            .onAppear { if let last, !words { buttons?.stand(id, last, panel: panel) } }
            .onDisappear { buttons?.stand(id, nil, panel: panel) }
    }
}

/// A lift after a hold and a tap meant for the previous button must both be harmless.
private struct BarPress: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettledButton(configuration: configuration)
    }

    private struct SettledButton: View {
        let configuration: PrimitiveButtonStyleConfiguration
        @Environment(HoldStage.self) private var stage
        @State private var born = Date()

        var body: some View {
            Button {
                guard stage.tapsAllowed, Date().timeIntervalSince(born) >= DeskAnswers.deaf else { return }
                configuration.trigger()
            } label: { configuration.label }
            .buttonStyle(PressScaleStyle())
            .onAppear { born = Date() }
            .barButton()
        }
    }
}

struct BarRoom: Equatable, Sendable {
    var height: CGFloat = 600
    var gap: CGFloat = 0
}

/// A safe-area bar can itself have zero insets on a phone with a home indicator.
/// Read its own window, including when another column owns the keyboard.
struct BarWindow: UIViewRepresentable {
    @Binding var room: BarRoom

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.publish = { if room != $0 { room = $0 } }
        view.measure()
    }

    final class Probe: UIView {
        var publish: ((BarRoom) -> Void)?
        private var previous: BarRoom?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if window != nil {
                center.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
                measure()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        @objc private func keyboardChanged(_ note: Notification) { measure() }

        func measure() {
            guard let window else { return }
            let bottom = window.safeAreaInsets.bottom
            let covered = max(bottom, window.keyboardLayoutGuide.layoutFrame.height)
            let gap: CGFloat = covered > bottom ? 8 : (bottom == 0 && UIDevice.current.userInterfaceIdiom == .phone ? 14 : 0)
            let value = BarRoom(height: window.bounds.height - window.safeAreaInsets.top - covered, gap: gap)
            guard previous != value else { return }
            previous = value
            Task { @MainActor [weak self] in self?.publish?(value) }
        }
    }
}
