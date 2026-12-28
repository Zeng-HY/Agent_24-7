import SwiftUI
import UIKit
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
                guard !chrome.drawer, !state.searching, !state.typing, !state.tuning, state.quick == nil else { return false }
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
                header
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if proxy.size.height > 360, !state.typing, !state.searching, !state.tuning,
                       state.asking == nil, model.sayBox.words == nil, state.quick == nil {
                        RecentChats(model: model)
                    }
                    HomeBar(model: model, state: state)
                }.frame(maxWidth: 560)
            }
            .overlay(alignment: .bottom) {
                if !chrome.drawer, state.quick == .settings {
                    HomeQuickPanel(model: model, panel: .settings) {}
                }
            }
        }
        .background(HomeInk.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.homeMoving, $moving)
        .environment(\.homeGroup, $group)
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
                GiltDisc(symbol: "line.3.horizontal", label: L("目录")) {
                    guard !stage.busy, !stage.dictating else { return }
                    dismissHomeKeyboard()
                    chrome.openDrawer()
                }.accessibilityIdentifier("home.directory")
                Spacer()
                NewConversationDisc(model: model, reading: false)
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

@MainActor
func dismissHomeKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Use the same @new workspace as the original composer. Never pass a chat draft to startNew.
struct NewConversationDisc: View {
    let model: AppModel
    let reading: Bool
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @State private var starting = false

    var body: some View {
        GiltDisc(symbol: "square.and.pencil", label: L("新建对话")) {
            guard !starting, !stage.busy, !stage.dictating, !chrome.drawer,
                  let owner = model.homePlace, !model.expired, model.workspace.pane == nil,
                  model.pendingNew == nil else { return }
            let single = page.included.count == 1 ? page.included.first : nil
            let current = model.openItem?.app ?? page.aim?.app ?? single ?? model.app
            let target = model.freshApps.contains(current) ? current : model.freshTarget()?.app ?? model.app
            let chat = model.chat?.id
            let screen = model.screen
            starting = true
            dismissHomeKeyboard()
            page.rest()
            page.tuning = false
            page.quick = nil
            Task { @MainActor in
                defer { starting = false }
                // Let the IME commit any marked text before the old workspace is unbound.
                await Task.yield()
                if screen == .reading { await model.conversation.flushDraft() }
                guard model.homePlace == owner, !model.expired, model.screen == screen,
                      model.chat?.id == chat, model.workspace.pane == nil, model.pendingNew == nil else { return }
                model.startNew(app: target)
            }
        }
        .disabled(starting || model.expired || model.pendingNew != nil)
        .accessibilityIdentifier(reading ? "page.new" : "home.new")
    }
}

private struct RecentChats: View {
    let model: AppModel
    @Environment(HomeState.self) private var state
    @Environment(HoldStage.self) private var stage

    var body: some View {
        let topics = state.recent(model)
        let owner = state.owner
        let binding = state.binding
        if !topics.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(topics) { topic in
                        let current = model.openItem?.key == topic.id
                        Button(action: stage.tap {
                            guard !current, owner == model.homePlace, binding == model.desk.bindingID,
                                  let found = state.recent(model).first(where: { $0.id == topic.id }) else { return }
                            dismissHomeKeyboard()
                            model.open(found.item)
                        }) {
                            HStack(spacing: 6) {
                                SourceMark(app: topic.item.app, size: 16)
                                Text(verbatim: topic.title).font(.subheadline.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 124, alignment: .leading)
                            }
                            .foregroundStyle(HomeInk.text)
                            .padding(.horizontal, 12).frame(minHeight: 36)
                            .background(current ? Gilt.gold.opacity(0.23) : HomeInk.under, in: Capsule())
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(verbatim: model.catalog.name(topic.item.app) + " " + topic.title))
                        .accessibilityAddTraits(current ? .isSelected : [])
                        .accessibilityIdentifier("home.recent." + topic.id)
                    }
                }
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(.plain)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("最近"))
            .accessibilityIdentifier("home.recent")
        }
    }
}
