import SwiftUI
import TeleplyModel
import TeleplyState

enum HomeInk {
    static let paper = Look.pair(0xFFFFFF, 0x000000)
    static let under = Look.pair(0xF0EFEC, 0x141412)
    static let text = Look.pair(0x111113, 0xF3F0E9)
    static let dim = Look.pair(0x74716A, 0x98948B)
    static let track = Look.pair(0xE9E7E1, 0x35332F)
}

struct HomeView: View {
    let model: AppModel
    var windowControlsInset: CGFloat = 0
    @Environment(HomeState.self) private var state
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var moving: Chat?
    @State private var group: DeskRow?
    @State private var usage = false
    @State private var drag: CGFloat?
    @State private var mountedGrid = false

    var body: some View {
        @Bindable var page = state
        GeometryReader { proxy in
            let width = proxy.size.width
            let offset = state.all ? CGFloat.zero : width
            ZStack {
                // Keep the actual scroll view alive while the grid or search travels over it.
                HomeCollection(model: model, grid: false)
                    .allowsHitTesting(!state.all && !state.searching)
                    .accessibilityHidden(state.all || state.searching)
                if mountedGrid || state.all {
                    HomeCollection(model: model, grid: true)
                        .background(HomeInk.paper)
                        .offset(x: still ? offset : drag ?? offset)
                        .allowsHitTesting(state.all && !state.searching)
                        .accessibilityHidden(!state.all || state.searching)
                        .transition(still ? .identity : .move(edge: .trailing))
                }
                if state.searching { HomeSearch(model: model).background(HomeInk.paper) }
            }
            .contentShape(Rectangle())
            .clipped()
            .gesture(SidePan(stage: stage, begins: { vx in
                guard !chrome.drawer, !state.searching, !state.typing, state.quick == nil else { return false }
                return state.all ? vx > 0 : vx < 0
            }, change: { x in
                state.sliding = true
                mountedGrid = true
                drag = min(width, max(0, offset + x))
            }, finish: { x, speed, cancelled in
                let direction: CGFloat = state.all ? 1 : -1
                let complete = abs(speed) > 550 ? speed * direction > 0 : direction * x > width * 0.4
                withAnimation(still ? nil : Gilt.motion, completionCriteria: .removed) {
                    if !cancelled && complete { state.turn(toAll: !state.all) }
                    drag = nil
                } completion: {
                    if drag == nil { state.sliding = false }
                }
            }))
            .safeAreaBar(edge: .top, spacing: 0) {
                if !state.searching { header }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                HomeBar(model: model, state: state).frame(maxWidth: 560)
            }
            .overlay(alignment: .bottom) {
                if !chrome.drawer, let panel = state.quick {
                    HomeQuickPanel(model: model, panel: panel) { usage = true }
                }
            }
        }
        .background(HomeInk.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.homeMoving, $moving)
        .environment(\.homeGroup, $group)
        .sheet(isPresented: $usage) { NavigationStack { UsageView(model: model) } }
        .sheet(item: $group) { row in
            HomeGroupSheet(model: model, id: row.id).environment(state)
        }
        .sheet(item: $moving) { chat in MoveToGroupSheet(model: model, chat: chat) }
        .alert("改名", isPresented: naming, presenting: state.naming) { row in
            TextField("名字", text: $page.name).accessibilityIdentifier("home.rename.name")
            Button("好") {
                let name = state.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { model.onDesk { await $0.name(row.id, name) } }
            }.accessibilityIdentifier("home.rename.ok")
            Button("取消", role: .cancel) {}.accessibilityIdentifier("home.rename.cancel")
        }
        .onChange(of: model.homePlace) { moving = nil; group = nil; mountedGrid = false; drag = nil }
        .onChange(of: state.all) { _, active in
            if active { mountedGrid = true }
            state.asking = nil
        }
        .onDisappear { drag = nil; state.sliding = false; state.scrolling = false }
    }

    private var naming: Binding<Bool> {
        Binding(get: { state.naming != nil }, set: { if !$0 { state.naming = nil } })
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack {
                if state.all {
                    GiltDisc(symbol: "line.3.horizontal", label: L("回去")) { state.turn(toAll: false) }
                        .accessibilityIdentifier("home.all")
                } else {
                    GiltDisc(symbol: "line.3.horizontal.decrease", label: L("目录")) { chrome.openDrawer() }
                        .accessibilityIdentifier("home.directory")
                    Spacer()
                    GiltDisc(symbol: "square.grid.2x2", label: L("全部")) {
                        mountedGrid = true
                        state.turn(toAll: true)
                    }
                    .accessibilityIdentifier("home.all")
                }
                if state.all { Spacer() }
            }
            .padding(.horizontal, 18).padding(.leading, windowControlsInset)
            HomeNotes(model: model)
        }.padding(.vertical, 3)
    }
}

extension EnvironmentValues {
    @Entry var homeGroup: Binding<DeskRow?> = .constant(nil)
    @Entry var homeMoving: Binding<Chat?> = .constant(nil)
    @Entry var homePictures: Namespace.ID? = nil
}

extension View {
    /// Only the pictures travel. The row's tap area stays in the list.
    @ViewBuilder
    func homePicture(_ id: String, in pictures: Namespace.ID?) -> some View {
        if let pictures {
            matchedGeometryEffect(id: id, in: pictures)
        } else {
            self
        }
    }
}
