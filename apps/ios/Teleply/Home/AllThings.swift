import SwiftUI
import TeleplyModel
import TeleplyState

func homeHeading(_ key: String, _ group: HomeSort, _ model: AppModel) -> String {
    if group == .who { return model.catalog.name(key) }
    return key.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? L("没放进项目")
}

struct HomeCollection: View {
    let model: AppModel
    let grid: Bool
    @Environment(HomeState.self) private var state
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @ScaledMetric private var cell: CGFloat = 96

    var body: some View {
        let data = state.directory
        let jobs = data.jobs.filter { state.allows($0.app) }
        let active = data.active.filter { state.shows($0) }
        let empty = jobs.isEmpty && active.isEmpty && !data.quiet.contains { state.shows($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(jobs) { job in
                    Button { model.open(job) } label: {
                        HStack {
                            SourceMark(app: job.app, size: 17)
                            Text(verbatim: job.name).font(.headline)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.frame(minHeight: 60).contentShape(Rectangle())
                    }.accessibilityIdentifier("home.capsule." + job.id)
                }
                ForEach(Array(active.enumerated()), id: \.element.id) { index, topic in
                    HomeTopicRow(model: model, topic: topic, grid: grid, activeIndex: index)
                }
                ForEach(state.sections(grid ? data.grid : data.list, model: model)) { section in
                    let topics = section.topics.filter { state.shows($0) }
                    if !topics.isEmpty && (grid || state.sort != .state) { heading(section.id) }
                    if grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 18, alignment: .topLeading)],
                                  alignment: .leading, spacing: 20) {
                            ForEach(topics) { topic in
                                HomeTopicRow(model: model, topic: topic, grid: true)
                            }
                        }
                    } else {
                        ForEach(topics) { topic in HomeTopicRow(model: model, topic: topic) }
                    }
                }
                MoreHomeRows(model: model)
            }
            .padding(.horizontal, 24).padding(.vertical, 9)
            .frame(maxWidth: 720)
        }
        .environment(\.homeAnimating, grid == state.all && !state.searching && !chrome.drawer)
        .scrollDisabled(stage.busy)
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollPhaseChange { _, phase in
            guard state.all == grid, !state.searching else { return }
            state.scrolling = phase != .idle
            if phase == .interacting { state.tuning = false; state.asking = nil }
        }
        .overlay {
            if empty && !HomeNotes(model: model).shown && data.partial.isEmpty {
                if model.homeFromMemory { DelayedProgressLine(busy: true) }
                else if state.included.isEmpty { ContentUnavailableView("还没有对话", systemImage: "bubble.left") }
                else {
                    Button { state.select(nil, from: []) } label: {
                        Label(L("全部应用"), systemImage: "arrow.counterclockwise").frame(minHeight: 44)
                    }.accessibilityIdentifier("home.sources.reset")
                }
            }
        }
        .onTapGesture { state.tuning = false }
        // A filter can exclude every item of the initial 40. Request the server's full phone window.
        .onChange(of: model.desk.on && model.desk.book.more && !state.included.isEmpty, initial: true) { _, load in
            if load { model.desk.show(400) }
        }
        .accessibilityIdentifier(grid ? "home.all.page" : "home")
        .onChange(of: state.all || state.searching, initial: true) { _, expanded in
            if expanded && model.desk.on { model.desk.show(400) }
        }
        .onChange(of: model.desk.on, initial: true) { _, live in
            if live && (state.all || state.searching) { model.desk.show(400) }
        }
    }

    private func heading(_ id: String) -> some View {
        HStack(spacing: 10) {
            if state.sort == .who { SourceMark(app: id, size: 15, color: HomeInk.dim) }
            else { Image(systemName: "folder") }
            Text(verbatim: homeHeading(id, state.sort, model))
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(HomeInk.dim)
        .padding(.top, 20).padding(.bottom, 12)
        .accessibilityAddTraits(.isHeader)
    }
}

struct MoreHomeRows: View {
    let model: AppModel
    @Environment(HomeState.self) private var state
    @State private var loading = false

    var body: some View {
        if model.desk.on && model.desk.book.more && model.desk.asking < 400 {
            Button("显示更多") { model.desk.show(400) }
                .frame(maxWidth: .infinity, minHeight: 44)
                .accessibilityIdentifier("home.earlier")
        }
        if !state.directory.partial.isEmpty && model.desk.on {
            Button {
                loading = true
                let owner = model.homePlace
                Task {
                    defer { loading = false }
                    for row in state.directory.partial.prefix(12) {
                        guard owner == model.homePlace else { return }
                        await state.fetch(row, model: model)
                    }
                }
            } label: {
                if loading { ProgressView() } else { Text("展开更多对话") }
            }
            .frame(maxWidth: .infinity, minHeight: 44).disabled(loading)
        }
    }
}

struct ComputerMenu: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @State private var archived = false
    @State private var aside: AsideSheet.Kind?

    var body: some View {
        Menu {
            computers
            Button("收起来的") { aside = .away }.accessibilityIdentifier("all.away")
            Button("归档") { archived = true }.accessibilityIdentifier("all.archive")
            Button("自动任务") { aside = .programs }.accessibilityIdentifier("all.programs")
            Divider()
            Button("我的电脑") { model.showComputers() }.accessibilityIdentifier("all.computers")
            Button("设置") { chrome.settings = true }.accessibilityIdentifier("all.settings")
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer").frame(width: 24).padding(.trailing, 6)
                Text(verbatim: model.device?.label ?? L("我的电脑"))
                    .scaledFont(17, .semibold, relativeTo: .title3)
                    .foregroundStyle(Look.ink).lineLimit(1)
                Image(systemName: "chevron.down").scaledFont(18).foregroundStyle(Look.dim)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("all.computer")
        .sheet(isPresented: $archived) { NavigationStack { ArchivedView(model: model) } }
        .sheet(item: $aside) { kind in AsideSheet(model: model, kind: kind) }
    }

    @ViewBuilder
    private var computers: some View {
        let devices = model.account?.devices ?? []
        if devices.count > 1 {
            ForEach(devices) { device in
                let current = device.id == model.device?.id
                let name = device.connectable ? device.label : LF("%@（电脑离线）", device.label)
                Button {
                    if !device.connectable { model.notice = "电脑离线，请在电脑上打开遥应。" }
                    else if !current { model.select(device) }
                } label: {
                    if current {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: name)
                    }
                }
                .accessibilityIdentifier("all.device." + device.id)
            }
            Divider()
        }
    }
}
