import SwiftUI
import TeleplyModel
import TeleplyState

struct HomeQuickPanel: View {
    let model: AppModel
    @State private var ordering = false
    @Environment(HomeState.self) private var page
    @Environment(Chrome.self) private var chrome
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                Color.clear.contentShape(Rectangle()).onTapGesture { close() }
                    .accessibilityHidden(true)
                ViewThatFits(in: .vertical) {
                    inside.fixedSize(horizontal: false, vertical: true)
                    ScrollView { inside }
                }
                .frame(maxWidth: 390)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .padding(8)
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { close() }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .sheet(isPresented: $ordering) { AssistantOrderSheet(model: model, state: page) }
    }

    private func close() { withAnimation(still ? nil : Gilt.motion) { page.quick = nil } }

    private var inside: some View {
        VStack(spacing: 2) {
            QuickPreferences(model: model)
            if page.sources(model).count >= 2 {
                Button { ordering = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.up.arrow.down").frame(width: 22)
                        Text("助手顺序")
                        Spacer()
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("home.sources.order")
            }
            Button {
                close()
                chrome.settings = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gearshape").frame(width: 22)
                    Text("全部设置")
                    Spacer()
                    Text(verbatim: AppVersion.display).font(.footnote).foregroundStyle(HomeInk.dim)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.settings.full")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.vertical, 14)
        .foregroundStyle(HomeInk.text)
    }
}

private struct QuickPreferences: View {
    let model: AppModel
    @AppStorage("teleply.home.type") private var size = 1
    private let styles = ["light", "system", "dark"]

    var body: some View {
        let theme = styles.firstIndex(of: model.theme) ?? 1
        let push = model.push
        VStack(alignment: .leading, spacing: 2) {
            StepPreference(icon: ["sun.max", "circle.lefthalf.filled", "moon"][theme], name: L("外观"),
                           options: ["浅色", "跟随系统", "深色"], selected: theme) { model.setAppearance(styles[$0]) }
            StepPreference(icon: "textformat.size", name: L("字号"), options: ["小", "标准", "大", "特大"],
                           selected: min(3, max(0, size))) { size = $0 }
            // The current push service offers registration only. Reflect its actual state.
            StepPreference(icon: "bell", name: L("通知"), options: ["不提醒", "推送通知"],
                           selected: push.phase == .on ? 1 : 0) { value in
                Task {
                    if value == 1 { await model.pushTurnOn() } else { await model.pushTurnOff() }
                    await model.islandLaunch()
                }
            }
            .disabled(push.working || push.phase == .checking || push.phase == .unavailable)
            if let message = push.note ?? push.syncError {
                Text(L(message)).font(.footnote).foregroundStyle(HomeInk.dim)
            }
            ForEach(model.account?.devices ?? []) { computer in
                let selected = computer.id == model.device?.id
                Button {
                    if !selected && computer.connectable { model.select(computer) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: computer.connectable ? "desktopcomputer" : "wifi.slash")
                            .frame(width: 22).foregroundStyle(HomeInk.dim)
                        Text(verbatim: computer.label).lineLimit(2)
                        Spacer()
                        if selected { Image(systemName: "checkmark") }
                        if !computer.connectable {
                            if let seen = model.lastOnline(computer) {
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text("离线")
                                    Text(seen, format: .dateTime.hour().minute())
                                        .monospacedDigit()
                                        .accessibilityLabel(Text(verbatim: L("上次在线") + seen.formatted()))
                                }.font(.caption)
                            } else { Text("离线").font(.footnote) }
                        }
                    }
                    .frame(minHeight: 50).contentShape(Rectangle())
                }
                .disabled(!computer.connectable)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .task(id: model.homePlace) { await model.pushRefresh() }
        .task(id: model.homePlace) { await model.refreshDevicePresence() }
    }
}

private struct StepPreference: View {
    let icon: String
    let name: String
    let options: [String]
    let selected: Int
    let set: (Int) -> Void
    @State private var preview: Int?

    var body: some View {
        let index = preview ?? selected
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { label(index).fixedSize(); Spacer(); track(index) }
            VStack(alignment: .leading, spacing: 0) { label(index); track(index) }
        }
        .frame(minHeight: 50)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: L(options[selected])))
        .accessibilityAdjustableAction { direction in
            let next = selected + (direction == .increment ? 1 : -1)
            if options.indices.contains(next) { set(next) }
        }
    }

    private func label(_ index: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(HomeInk.dim).frame(width: 22)
            Text(L(options[index]))
        }
    }

    private func track(_ index: Int) -> some View {
        let width = CGFloat(options.count) * 26 + 4
        return ZStack(alignment: .leading) {
            Capsule().fill(HomeInk.track).frame(width: width, height: 30)
            HStack(spacing: 0) {
                ForEach(options.indices, id: \.self) { _ in
                    Circle().fill(HomeInk.dim.opacity(0.35)).frame(width: 4, height: 4).frame(width: 26)
                }
            }.padding(.leading, 2)
            Circle().fill(.white).frame(width: 26, height: 26)
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                .offset(x: CGFloat(index) * 26 + 2)
        }
        .frame(width: width, height: 44).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { point in
                preview = min(options.count - 1, max(0, Int((point.location.x - 2) / 26)))
            }
            .onEnded { _ in
                if let preview, selected != preview { set(preview) }
                preview = nil
            })
    }
}
