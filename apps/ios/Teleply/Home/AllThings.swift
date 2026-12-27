import SwiftUI
import TeleplyModel
import TeleplyState

/// 全部 (docs/ios-desk/design.md §5): every thing as a picture, by 状态, 谁 or 项目.
struct AllThings: View {
    let model: AppModel
    let state: HomeState

    @Environment(\.allBoard) private var board
    @Environment(\.allInset) private var inset
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(HoldStage.self) private var stage
    @State private var limit = 120
    @State private var aside: CGFloat = 0
    @State private var sliding = false

    var body: some View {
        let groups = homeGroups(board, by: state.sort, projects: model.projectNames)
        let count = groups.reduce(0) { $0 + $1.tiles.count }
        GeometryReader { proxy in
            let width = proxy.size.width
            let columns = width < 360 ? 3 : (width > 520 ? 5 : 4)
            ScrollView {
                grid(visible(groups), columns: columns)
                    .frame(minHeight: proxy.size.height, alignment: .top)
                    .contentShape(Rectangle())
                    .offset(x: aside)
                    .gesture(SidePan(stage: stage, begins: { $0 > 0 }, change: change, finish: finish))
            }
            .defaultScrollAnchor(.top)
            .scrollDisabled(stage.busy)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY - geometry.contentInsets.bottom >= geometry.contentSize.height - 800
            } action: { _, near in
                if near && limit < count { limit += 80 }
            }
            .contentShape(Rectangle())
            .onTapGesture { if stage.tapsAllowed { rest() } }
            .accessibilityIdentifier("home.all.page")
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HomeNotes(model: model)
                    ComputerMenu(model: model)
                        .padding(.horizontal, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, inset)
                .background(Look.desk, ignoresSafeAreaEdges: .top)
            }
        }
        .onAppear {
            model.desk.show(400)
            model.loadProjects()
        }
        .onDisappear {
            if sliding { finish(0, 0, true) }
        }
        .onChange(of: groups.map { $0.tiles.map(\.id) }, initial: true) { state.moved = Date() }
        .onChange(of: model.desk.on) { _, on in
            // A visit can begin on remembered paper, before show can raise the feed's limit.
            if on && model.desk.asking < 400 { model.desk.show(400) }
        }
    }

    private func change(_ x: CGFloat) {
        if !sliding {
            sliding = true
            stage.busy = true
        }
        aside = max(0, x) * 0.5
    }

    private func finish(_ x: CGFloat, _ speed: CGFloat, _ cancelled: Bool) {
        // A reversed drag can be back at zero and still own the touch.
        guard sliding else { return }
        sliding = false
        if !cancelled && (x > 60 || speed > 500) {
            state.moved = Date()
            state.turn(toAll: false)
        } else {
            withAnimation(still ? nil : Look.move) { aside = 0 }
        }
        stage.busy = false
    }

    private func rest() {
        state.pulled = nil
        if state.typing { state.rest() }
    }

    /// A single budget across groups. Empty headings must not appear below the last visible tile.
    private func visible(_ groups: [HomeGroup]) -> [HomeGroup] {
        var result: [HomeGroup] = []
        var left = limit
        for var group in groups {
            if left == 0 { break }
            if group.tiles.count > left { group.tiles = Array(group.tiles.prefix(left)) }
            left -= group.tiles.count
            result.append(group)
        }
        return result
    }

    private func grid(_ groups: [HomeGroup], columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups) { group in
                heading(group)
                    .scaledFont(14, relativeTo: .subheadline)
                    .foregroundStyle(Look.dim)
                    .lineLimit(1)
                    .frame(minHeight: 20)
                    .padding(.horizontal, 8)
                    .padding(.top, 20).padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                tiles(group.tiles, columns: columns)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .animation(still ? .easeInOut(duration: 0.2) : Look.move, value: state.sort)
    }

    @ViewBuilder
    private func heading(_ group: HomeGroup) -> some View {
        switch group.kind {
        case .asks: Text("等你定")
        case .going: Text("在做")
        case .fresh: Text("刚做完")
        case .pinned: Text("置顶的")
        case .before: Text("以前的")
        case .loose: Text("没有项目")
        case .project: Text(verbatim: group.title)
        case .who:
            HStack(spacing: 7) {
                SourceMark(app: group.app, size: 16)
                Text(verbatim: Labels.sourceName(group.app, catalog: model.catalog))
            }
        }
    }

    private func tiles(_ tiles: [HomeTile], columns: Int) -> some View {
        let starts = Array(stride(from: 0, to: tiles.count, by: columns))
        return VStack(spacing: 15) {
            ForEach(starts, id: \.self) { start in
                let row = tiles[start..<min(start + columns, tiles.count)]
                HStack(alignment: .top, spacing: 4) {
                    ForEach(row) { tile in
                        TileButton(model: model, state: state, tile: tile)
                            .transition(.opacity)
                    }
                    ForEach(row.count..<columns, id: \.self) { _ in
                        Color.clear.frame(height: 0).frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
            }
        }
    }
}

private struct TileButton: View {
    let model: AppModel
    let state: HomeState
    let tile: HomeTile
    @Environment(MadeOpening.self) private var opening
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeMoving) private var moving
    @Environment(\.homePictures) private var pictures

    var body: some View {
        VStack(spacing: 0) {
            main
            if let row = tile.ask?.row ?? tile.going?.row, row.count > 1 {
                HomeGroupButton(row: row)
                    .foregroundStyle(Look.dim)
            }
        }
    }

    private var main: some View {
        Button(action: stage.tap {
            guard state.settled else { return }
            if let item = tile.item { model.open(item) }
            else if let going = tile.going { model.open(going) }
        }) {
            VStack(spacing: 7) {
                icon
                    .frame(width: 64, height: 68)
                    .homePicture(tile.id, in: pictures)
                    .accessibilityHidden(true)
                Text(verbatim: tile.name)
                    .scaledFont(13, relativeTo: .caption, lineHeight: 18 / 13)
                    .foregroundStyle(Look.ink)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 2)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("all.tile." + tile.id)
        .holdToSay { _ in target() }
    }

    @ViewBuilder
    private var icon: some View {
        if let thing = tile.thing {
            PaperView(face: model.face(of: thing), name: thing.name, app: tile.app, size: .tile,
                      fresh: thing.fresh, stacked: thing.count > 1,
                      picture: { await model.desk.picture($0, $1) })
        } else if let going = tile.going {
            AgentDisc(app: tile.app, size: 60, ring: going.homeRing)
        } else if tile.ask != nil {
            AgentDisc(app: tile.app, size: 60, ring: .ask)
        }
    }

    private func target() -> HoldTarget? {
        if let thing = tile.thing { return homeTarget(thing, model, state, moving, opening) }
        if let going = tile.going { return homeTarget(going, model, state) }
        if let ask = tile.ask { return homeTarget(ask, state) }
        return nil
    }
}

private struct ComputerMenu: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @State private var usage = false
    @State private var archived = false
    @State private var aside: AsideSheet.Kind?

    var body: some View {
        Menu {
            computers
            if (model.knownApps ?? []).contains(where: { model.showsUsage($0) }) {
                Button("用量") { usage = true }.accessibilityIdentifier("all.usage")
            }
            Button("收起来的") { aside = .away }.accessibilityIdentifier("all.away")
            Button("归档") { archived = true }.accessibilityIdentifier("all.archive")
            Button("自动任务") { aside = .programs }.accessibilityIdentifier("all.programs")
            Divider()
            Button("我的电脑") { model.showComputers() }.accessibilityIdentifier("all.computers")
            Button("设置") { chrome.settings = true }.accessibilityIdentifier("all.settings")
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: model.device?.label ?? L("我的电脑"))
                    .scaledFont(19, .semibold, relativeTo: .title3)
                    .foregroundStyle(Look.ink).lineLimit(1)
                Image(systemName: "chevron.down").scaledFont(18).foregroundStyle(Look.dim)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityIdentifier("all.computer")
        .sheet(isPresented: $usage) { NavigationStack { UsageView(model: model) } }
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

struct HomeSortBar: View {
    let state: HomeState
    @Environment(HoldStage.self) private var stage
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 0) {
            sort(.state, "状态")
            sort(.who, "谁")
            sort(.project, "项目")
        }
        .padding(.horizontal, 4)
        .frame(height: 46)
        .background(Look.float, in: RoundedRectangle(cornerRadius: 23))
        .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(Look.line, lineWidth: 0.5) }
        .shadow(color: Look.black.opacity(0.16), radius: 24, y: 8)
        .padding(.horizontal, Look.side)
    }

    private func sort(_ sort: HomeSort, _ name: String) -> some View {
        let selected = state.sort == sort
        let fill = scheme == .dark ? Look.onBlack : Look.black
        let ink = scheme == .dark ? Look.black : Look.onBlack
        return Button(action: stage.tap {
            withAnimation(still ? .easeInOut(duration: 0.2) : Look.move) { state.sort = sort }
        }) {
            Text(LK(name))
                .scaledFont(15, selected ? .semibold : .regular, relativeTo: .subheadline)
                .foregroundStyle(selected ? ink : Look.ink2)
                .lineLimit(1).minimumScaleFactor(0.45)
                .padding(.horizontal, 20)
                .frame(minWidth: 44).frame(height: 38)
                .background(selected ? fill : Color.clear, in: Capsule())
                .frame(height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("all.sort." + sort.rawValue)
    }
}
