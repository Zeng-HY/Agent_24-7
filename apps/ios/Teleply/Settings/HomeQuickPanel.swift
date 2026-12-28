import SwiftUI
import TeleplyModel
import TeleplyState

struct HomeQuickPanel: View {
    let model: AppModel
    let panel: HomePanel
    let usage: () -> Void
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
    }

    private func close() { withAnimation(still ? nil : Gilt.motion) { page.quick = nil } }

    private var inside: some View {
        VStack(spacing: 2) {
            if panel == .settings {
                QuickPreferences(model: model)
                Button {
                    close()
                    chrome.settings = true
                } label: {
                    HStack {
                        Image(systemName: "gearshape")
                        Text("全部设置")
                        Spacer()
                        Text(verbatim: AppVersion.display).font(.footnote).foregroundStyle(HomeInk.dim)
                    }.frame(minHeight: 44)
                }.accessibilityIdentifier("home.settings.full")
            } else {
                QuickUsage(model: model)
                Button {
                    close()
                    usage()
                } label: {
                    Label("用量详情", systemImage: "chevron.right").frame(minHeight: 44)
                }
            }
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
                        if !computer.connectable { Text("离线").font(.footnote) }
                    }
                    .frame(minHeight: 50).contentShape(Rectangle())
                }
                .disabled(!computer.connectable)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .task(id: model.homePlace) { await model.pushRefresh() }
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

private struct QuickUsage: View {
    let model: AppModel
    @State private var report: UsageReport?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report {
                if report.codex.available { limits("codex", report.codex.windows, "") }
                if report.claude.available { limits("claude", report.claude.windows, report.claude.text) }
                ForEach(report.agents.keys.sorted(), id: \.self) { app in
                    if let agent = report.agents[app], agent.available {
                        limits(app, agent.windows, agent.text)
                    }
                }
                if !report.codex.available && !report.claude.available && !report.agents.values.contains(where: \.available) {
                    Text("暂时读不到用量").font(.footnote)
                }
            } else if let error {
                Text(verbatim: error).font(.footnote)
            } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .task(id: model.homePlace) {
            let owner = model.homePlace
            do {
                let data = try await model.deviceCall("usage", query: [("live", "1")])
                guard !Task.isCancelled, model.homePlace == owner else { return }
                report = UsageReport.parse(data)
            } catch {
                if !Task.isCancelled, model.homePlace == owner { self.error = describe(error) }
            }
        }
    }

    private func limits(_ app: String, _ windows: [UsageWindow], _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SourceMark(app: app, size: 21, color: HomeInk.text)
            if windows.isEmpty { Text(verbatim: text.isEmpty ? model.catalog.name(app) : text).bold() }
            else {
                VStack(spacing: 8) {
                    ForEach(Array(windows.enumerated()), id: \.offset) { idx, window in
                        let left = max(0, min(100, 100 - window.usedPercent))
                        HStack {
                            GeometryReader { proxy in
                                HomeInk.track.overlay(alignment: .leading) {
                                    Gilt.gold.frame(width: proxy.size.width * CGFloat(left) / 100)
                                }.clipShape(Capsule())
                            }.frame(height: idx == 0 ? 14 : 5)
                            Text(verbatim: reset(window, left)).font(.subheadline).monospacedDigit()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: [model.catalog.name(app), window.name, L("剩余"),
                                                            "\(left)%", reset(window, left)].joined(separator: " ")))
                    }
                }
            }
        }
    }

    private func reset(_ window: UsageWindow, _ left: Int) -> String {
        guard let at = window.resetsAt, at > 0 else { return window.resetsText.isEmpty ? "\(left)%" : window.resetsText }
        let date = Date(timeIntervalSince1970: Double(at))
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.month().day())
    }
}
