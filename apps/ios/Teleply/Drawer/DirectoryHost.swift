import SwiftUI
import TeleplyModel
import TeleplyState

struct DirectoryHost<Content: View>: View {
    let model: AppModel
    let inset: CGFloat
    @ViewBuilder let content: Content
    @Environment(Chrome.self) private var chrome
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var travel: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, min(proxy.size.width - 64, 390))
            let rest = chrome.drawer ? width : 0
            let x = still ? rest : travel ?? rest
            ZStack(alignment: .leading) {
                DirectoryView(model: model, inset: inset)
                    .environment(\.homeAnimating, chrome.drawer)
                    .frame(width: width)
                    .allowsHitTesting(chrome.drawer)
                    .accessibilityHidden(!chrome.drawer)
                content
                    .background(HomeInk.paper)
                    .allowsHitTesting(!chrome.drawer)
                    .accessibilityHidden(chrome.drawer)
                    .overlay {
                        if chrome.drawer {
                            HomeInk.paper.opacity(0.55).ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture { chrome.closeDrawer() }
                                .accessibilityHidden(true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 46 * x / width, style: .continuous))
                    .offset(x: x)
            }
            .frame(width: proxy.size.width, alignment: .leading)
            .background(HomeInk.under.ignoresSafeArea())
            .clipped()
            .animation(still || travel != nil ? nil : Gilt.motion, value: chrome.drawer)
            .gesture(SidePan(stage: stage, begins: { velocity in
                guard !voiceOver, model.workspace.pane == nil, page.quick == nil,
                      !stage.dictating, !chrome.conversationDetails else { return false }
                if chrome.drawer { return velocity < 0 }
                guard velocity > 0 else { return false } // The conversation owns a leftward drag.
                return model.screen == .reading || (!page.all && !page.typing && !page.searching)
            }, change: { dx in
                page.sliding = true
                travel = min(width, max(0, rest + dx))
            }, finish: { dx, speed, cancelled in
                let keep = chrome.drawer ? dx > -width * 0.4 : dx > width * 0.4
                let open = cancelled ? chrome.drawer : abs(speed) > 550 ? speed > 0 : keep
                withAnimation(still ? nil : Gilt.motion, completionCriteria: .removed) {
                    travel = nil
                    if open != chrome.drawer {
                        if open { chrome.openDrawer() } else { chrome.closeDrawer() }
                    }
                } completion: {
                    if travel == nil { page.sliding = false }
                }
            }))
            .onChange(of: chrome.drawer) { _, open in
                page.tuning = false
                page.quick = nil
                if open {
                    page.rest()
                    model.desk.show(400)
                }
            }
            .onChange(of: model.homePlace) { travel = nil }
            .onChange(of: model.conversation.key) { if chrome.drawer { chrome.closeDrawer() } }
            .onDisappear {
                travel = nil
                page.sliding = false
                chrome.closeDrawer()
            }
        }
    }
}

private struct DirectoryView: View {
    let model: AppModel
    let inset: CGFloat
    @Environment(HomeState.self) private var page
    @Environment(Chrome.self) private var chrome
    @State private var expanded: Set<String> = []
    @State private var pinned = false
    @State private var archive = false
    @State private var usage = false

    private var selected: String? {
        guard model.screen == .reading, let chat = model.chat else { return nil }
        return rowKey(chat)
    }

    var body: some View {
        let data = page.directory
        let current = selected.flatMap { data.roots[$0] } ?? selected
        let project = current.flatMap { data.topics[$0]?.project } ?? ""
        VStack(spacing: 0) {
            ComputerMenu(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16 + inset).padding(.bottom, 14)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Button {
                            chrome.closeDrawer()
                            page.resetPages()
                            if model.screen == .reading { model.back() }
                        } label: { label("clock", L("最近")) }
                        .accessibilityIdentifier("directory.recent")
                        Button { pinned.toggle() } label: { label("pin", L("置顶")) }
                            .disabled(data.pins.isEmpty)
                            .accessibilityIdentifier("directory.pins")
                        if pinned {
                            ForEach(data.pins) { topic in line(topic, selected: false, pin: true) }
                        }
                        ForEach(data.folders) { section in
                            let open = expanded.contains(section.id)
                            Button {
                                if open { expanded.remove(section.id) } else { expanded.insert(section.id) }
                            } label: {
                                label(open ? "folder.open" : "folder", homeHeading(section.id, page.sort, model))
                                    .fontWeight(.semibold)
                            }
                            .accessibilityValue(Text(open ? "已展开" : "已折叠"))
                            .contextMenu {
                                if page.sort != .who {
                                    let sources = Set(section.topics.map { $0.item.app })
                                    ForEach(model.freshApps.filter { sources.contains($0) }, id: \.self) { app in
                                        Button {
                                            chrome.closeDrawer()
                                            model.startNew(app: app, folder: section.id, projectless: section.id.isEmpty)
                                        } label: {
                                            Label(L("新建对话") + " · " + model.catalog.name(app), systemImage: "plus")
                                        }
                                    }
                                }
                            }
                            .padding(.top, 8)
                            if open {
                                ForEach(section.topics) { topic in
                                    line(topic, selected: current == topic.id, pin: false).id(topic.id)
                                }
                            }
                        }
                        if let key = selected, data.topics[key] == nil, let chat = model.chat {
                            label("bubble.left", chat.title).bold().background(HomeInk.paper, in: Capsule())
                        }
                        MoreHomeRows(model: model)
                    }
                    .buttonStyle(.plain)
                }
                .scrollIndicators(.hidden)
                .onChange(of: [String(chrome.drawerOpenings), current ?? "", project, page.sort.rawValue, String(data.folders.count)], initial: true) {
                    guard chrome.drawer, let current, let topic = data.topics[current] else { return }
                    expanded.insert(page.sort == .who ? topic.item.app : topic.project)
                    Task { @MainActor in
                        await Task.yield()
                        guard chrome.drawer else { return }
                        scroll.scrollTo(current, anchor: .center)
                    }
                }
            }
            HStack {
                HStack(spacing: 0) {
                    HomeTool(symbol: "archivebox", label: L("归档")) { archive = true }
                        .accessibilityIdentifier("directory.archive")
                    if (model.knownApps ?? []).contains(where: { model.showsUsage($0) }) {
                        HomeTool(symbol: "gauge.with.dots.needle.50percent", label: L("用量")) { page.quick = .usage }
                            .accessibilityIdentifier("directory.usage")
                    }
                }.glassEffect(.regular, in: Capsule())
                Spacer()
                GiltDisc(symbol: "gearshape", label: L("设置"), size: 50) { page.quick = .settings }
                    .accessibilityIdentifier("directory.settings")
            }
            .padding(.horizontal, 18).padding(.vertical, 6)
        }
        .background(HomeInk.under.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if chrome.drawer, let panel = page.quick {
                HomeQuickPanel(model: model, panel: panel) { usage = true }
            }
        }
        .sheet(isPresented: $archive) { NavigationStack { ArchivedView(model: model) } }
        .sheet(isPresented: $usage) { NavigationStack { UsageView(model: model) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drawer")
        .accessibilityAction(.escape) { chrome.closeDrawer() }
        .onChange(of: model.homePlace) { expanded = []; pinned = false }
    }

    private func label(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22)
            Text(verbatim: title).lineLimit(2)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func line(_ topic: HomeTopic, selected: Bool, pin: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                chrome.closeDrawer()
                if self.selected != topic.id { model.open(topic.item) }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: topic.title).lineLimit(1).fontWeight(selected || topic.unread ? .semibold : .regular)
                    Spacer(minLength: 2)
                    if topic.status != .quiet { HomeIndicator(topic: topic, compact: true) }
                    else if topic.unread { Circle().frame(width: 6, height: 6) }
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(selected && self.selected == topic.id ? HomeInk.paper : .clear, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22))
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected && self.selected == topic.id ? .isSelected : [])
            .accessibilityIdentifier((pin ? "directory.pin." : "directory.chat.") + topic.id)
            if !pin {
                if selected, let key = self.selected, key != topic.id, let child = page.directory.topics[key] {
                    Button { chrome.closeDrawer() } label: {
                        Label(child.title, systemImage: "arrow.turn.down.right")
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .background(HomeInk.paper, in: Capsule())
                    }.accessibilityAddTraits(.isSelected)
                }
                ChildButton(model: model, topic: topic, glass: false)
                    .padding(.leading, 14)
            }
        }
        .padding(.leading, 44)
    }
}
