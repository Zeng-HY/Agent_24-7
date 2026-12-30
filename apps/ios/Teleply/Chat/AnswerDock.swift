import SwiftUI
import TeleplyModel
import TeleplyState

/// Shared across the page so a touch outside the actual button also disarms it.
@MainActor @Observable final class PageConfirmation {
    private var current: UUID?
    private var until = ContinuousClock.now
    @ObservationIgnored private var frame = CGRect.zero

    func matches(_ id: UUID) -> Bool { current == id && ContinuousClock.now < until }
    func clear(_ id: UUID? = nil) {
        // Said on every step of a drag: nobody has to look again when nothing was armed.
        if current != nil, id == nil || current == id { current = nil }
    }
    func move(_ id: UUID, to rect: CGRect) {
        if current == id { frame = rect }
    }
    func touched(_ point: CGPoint) {
        if !frame.contains(point) { clear() }
    }
    func arm(_ id: UUID, inside rect: CGRect) {
        current = id
        frame = rect
        until = ContinuousClock.now.advanced(by: .seconds(4))
        let deadline = until
        Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            if self?.until == deadline { self?.clear(id) }
        }
    }
}

struct AnswerDock: View {
    let model: AppModel
    let rec: DeskRecord
    let minimize: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var room = BarRoom()
    @State private var height: CGFloat = 160

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 46, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: minimize) {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }
                .accessibilityLabel(Text("收起问题，继续输入"))
                Spacer()
                if rec.canStop || rec.needsCheck(model.desk) {
                    TurnDisc(model: model, rec: rec, size: 44)
                }
            }
            ScrollView {
                DeskCardStage(model: model, rec: rec)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, max(90, room.height * 0.66 - 54)))
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
        .padding(.horizontal, 12)
        .background(scheme == .light ? Color(white: 0.07) : Color(white: 0.94), in: shape)
        .clipShape(shape)
        .environment(\.colorScheme, scheme == .light ? .dark : .light)
        .shadow(color: .black.opacity(0.16), radius: 18, y: 5)
        .background { BarWindow(room: $room).allowsHitTesting(false) }
        .padding(.horizontal, 8)
        .padding(.bottom, room.gap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page.question")
    }
}

struct PermissionNotice: View {
    let model: AppModel
    let receipt: DeskLink.Receipt

    var body: some View {
        let change = receipt.permission
        let when = change.pick.moment == "next" ? L("，下一条起") : change.pick.moment == "step" ? L("，下一步起") : ""
        let owner = model.desk.bindingID
        HStack(spacing: 6) {
            Label(change.pick.label + when, systemImage: "checkmark.shield")
                .padding(.leading, 14)
            if !change.was.isEmpty {
                Button {
                    guard model.openItem?.key == receipt.key else { return }
                    model.deskAction(owner) { await $0.undo(receipt) }
                } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }
                .disabled(model.desk.down)
                .accessibilityLabel(Text("撤销这项权限"))
                .accessibilityHint(Text("已放行的这一步不会撤回"))
                .accessibilityIdentifier("page.permission.undo")
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .padding(.trailing, change.was.isEmpty ? 14 : 0)
        .glassEffect(.regular, in: .capsule)
        .task(id: receipt.id) { AccessibilityNotification.Announcement(change.pick.label + when).post() }
    }
}
