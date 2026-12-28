import SwiftUI
import TeleplyModel
import TeleplyState

extension EnvironmentValues {
    @Entry var slideInsets: EdgeInsets = EdgeInsets()
}

extension View {
    /// Expand the layer *before* applying rounded clipping. The inverse padding keeps the
    /// original proposal for the navigation stack, scroll views and safe-area controls.
    func slideSurface(_ insets: EdgeInsets, radius: CGFloat, fill: Color) -> some View {
        self.padding(insets)
            .background(fill, ignoresSafeAreaEdges: [])
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                bottom: -insets.bottom, trailing: -insets.trailing))
    }
}

struct DirectoryHost<Content: View>: View {
    let model: AppModel
    let inset: CGFloat
    @ViewBuilder let content: Content
    @Environment(Chrome.self) private var chrome
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.slideInsets) private var edges
    @State private var travel: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, min(proxy.size.width - 64, 390))
            let rest = chrome.drawer ? width : 0
            let x = still ? rest : travel ?? rest
            ZStack(alignment: .leading) {
                DirectoryView(model: model, inset: inset, height: proxy.size.height)
                    .environment(\.homeAnimating, chrome.drawer)
                    .frame(width: width)
                    .allowsHitTesting(chrome.drawer && travel == nil)
                    .accessibilityHidden(!chrome.drawer)
                content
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
                    .slideSurface(edges, radius: 46 * x / width, fill: HomeInk.paper)
                    .offset(x: x)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .slideSurface(edges, radius: 0, fill: HomeInk.under)
            .background(HomeInk.under.ignoresSafeArea(.container))
            .animation(still || travel != nil ? nil : Gilt.motion, value: chrome.drawer)
            .gesture(SidePan(stage: stage, begins: { velocity in
                guard !voiceOver, model.workspace.pane == nil, page.quick == nil,
                      !stage.dictating, !chrome.conversationDetails else { return false }
                if chrome.drawer { return velocity < 0 }
                guard velocity > 0 else { return false } // The conversation owns a leftward drag.
                return model.screen == .reading || (!page.all && !page.typing && !page.searching && !page.tuning)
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
                    dismissHomeKeyboard()
                    page.rest()
                    model.desk.show(400)
                }
            }
            .onChange(of: proxy.size.width) { travel = nil; page.sliding = false }
            .onChange(of: model.homePlace) { travel = nil; page.sliding = false }
            .onChange(of: model.conversation.key) { if chrome.drawer { chrome.closeDrawer() } }
            .onDisappear {
                travel = nil
                page.sliding = false
                chrome.closeDrawer()
            }
        }
    }
}

/// The paper meets the content surface at its trailing edge. Only the fill extends
/// above and below the row, leaving the ScrollView and button hit testing unchanged.
private nonisolated struct DirectorySelection: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.height / 2, rect.width / 2)
        let join = min(CGFloat(14), rect.width / 2)
        let left = rect.minX, right = rect.maxX
        let top = rect.minY, bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: right, y: top - join))
        path.addArc(tangent1End: CGPoint(x: right, y: top),
                    tangent2End: CGPoint(x: right - join, y: top), radius: join)
        path.addLine(to: CGPoint(x: left + r, y: top))
        path.addArc(tangent1End: CGPoint(x: left, y: top),
                    tangent2End: CGPoint(x: left, y: top + r), radius: r)
        path.addArc(tangent1End: CGPoint(x: left, y: bottom),
                    tangent2End: CGPoint(x: left + r, y: bottom), radius: r)
        path.addLine(to: CGPoint(x: right - join, y: bottom))
        path.addArc(tangent1End: CGPoint(x: right, y: bottom),
                    tangent2End: CGPoint(x: right, y: bottom + join), radius: join)
        path.closeSubpath()
        return path
    }
}

private extension View {
    func directorySelection(_ selected: Bool) -> some View {
        background {
            if selected {
                DirectorySelection().fill(HomeInk.paper).allowsHitTesting(false)
            }
        }
    }
}

private struct DirectoryView: View {
    let model: AppModel
    let inset: CGFloat
    let height: CGFloat
    @Environment(HomeState.self) private var page
    @Environment(Chrome.self) private var chrome
    @State private var expanded: Set<String> = []
    @State private var pinned = false
    @State private var archive = false
    @State private var unfolded = Set<String>()

    private var selected: String? {
        guard model.screen == .reading, let chat = model.chat else { return nil }
        return rowKey(chat)
    }

    var body: some View {
        let data = page.directory
        let folders = page.sections(data.folders, model: model)
        let current = selected.flatMap { data.roots[$0] } ?? selected
        let currentGroup = current.flatMap { data.topics[$0] }.map {
            page.sort == .who ? $0.item.app : $0.project
        }
        VStack(spacing: 0) {
            ComputerMenu(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16 + inset).padding(.bottom, 6)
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
                        ForEach(folders) { section in
                            let open = expanded.contains(section.id)
                            Button {
                                if open { expanded.remove(section.id) } else { expanded.insert(section.id) }
                            } label: {
                                label(open ? "folder.open" : "folder", homeHeading(section.id, page.sort, model),
                                      app: page.sort == .who ? section.id : nil)
                                    .fontWeight(.semibold)
                            }
                            .accessibilityValue(Text(open ? "已展开" : "已折叠"))
                            .contextMenu {
                                if page.sort != .who {
                                    let sources = Set(section.topics.map { $0.item.app })
                                    ForEach(page.sources(model).filter { sources.contains($0) && model.freshApps.contains($0) }, id: \.self) { app in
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
                            HStack(spacing: 6) {
                                SourceMark(app: chat.app.isEmpty ? model.app : chat.app, size: 16)
                                Text(verbatim: chat.title).lineLimit(1).bold()
                            }
                            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .directorySelection(true)
                            .padding(.leading, 32)
                            .accessibilityAddTraits(.isSelected)
                        }
                        MoreHomeRows(model: model)
                    }
                    .buttonStyle(.plain)
                }
                .scrollIndicators(.hidden)
                .onChange(of: [String(chrome.drawerOpenings), current ?? "", currentGroup ?? "", page.sort.rawValue, String(folders.count)], initial: true) {
                    guard chrome.drawer, let current, let topic = data.topics[current] else { return }
                    expanded.insert(page.sort == .who ? topic.item.app : topic.project)
                    Task { @MainActor in
                        await Task.yield()
                        guard chrome.drawer else { return }
                        scroll.scrollTo(current, anchor: .center)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            DirectoryUsage(model: model, maxHeight: min(228, max(76, height * 0.32)))
                .frame(maxWidth: .infinity)
                .task(id: chrome.drawer) {
                    if chrome.drawer {
                        model.directoryQuota.refresh(model)
                        while !Task.isCancelled {
                            await model.refreshDevicePresence()
                            do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        }
                    }
                }
            HStack {
                GiltDisc(symbol: "archivebox", label: L("归档"), size: 50) { archive = true }
                    .accessibilityIdentifier("directory.archive")
                Spacer()
                GiltDisc(symbol: "gearshape", label: L("设置"), size: 50) { page.quick = .settings }
                    .accessibilityIdentifier("directory.settings")
            }
            .padding(.horizontal, 18).padding(.vertical, 6)
        }
        .background(HomeInk.under.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if chrome.drawer, page.quick == .settings {
                HomeQuickPanel(model: model, panel: .settings) {}
            }
        }
        .sheet(isPresented: $archive) { NavigationStack { ArchivedView(model: model) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drawer")
        .accessibilityAction(.escape) { chrome.closeDrawer() }
        .onChange(of: model.homePlace) { expanded = []; pinned = false; unfolded = [] }
    }

    private func label(_ symbol: String, _ title: String, app: String? = nil) -> some View {
        HStack(spacing: 12) {
            if let app { SourceMark(app: app, size: 18).frame(width: 22) }
            else { Image(systemName: symbol).frame(width: 22) }
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func line(_ topic: HomeTopic, selected: Bool, pin: Bool) -> some View {
        let children = page.directory.children[topic.id] ?? []
        let count = max(children.count, topic.childCount)
        let partial = topic.row.map { row in page.directory.partial.contains { $0.id == row.id } } ?? false
        let key = (pin ? "pin." : "chat.") + topic.id
        let show = unfolded.contains(key)
        let highlight = selected && self.selected == topic.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                destination(topic, selected: highlight, id: "directory." + key)
                if count > 0 || partial {
                    Button {
                        if show { unfolded.remove(key) }
                        else if children.isEmpty { chrome.closeDrawer(); page.childrenOf = topic }
                        else { unfolded.insert(key) }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: show ? "chevron.down" : "chevron.right").font(.caption2)
                            if count > 0 { Text(verbatim: String(count)).monospacedDigit() }
                            else { Image(systemName: "ellipsis") }
                            if let active = page.directory.childActivity[topic.id] {
                                HomeIndicator(topic: active, compact: true)
                            }
                        }
                        .font(.footnote.weight(.medium)).foregroundStyle(HomeInk.dim)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .fixedSize()
                    .accessibilityLabel(Text(verbatim: count > 0 ? LF("%lld 个子任务", count) : L("展开对话")))
                    .accessibilityValue(Text(show ? "已展开" : "已折叠"))
                    .accessibilityIdentifier((pin ? "directory.unfold.pin." : "home.unfold.") + (topic.row?.id ?? topic.id))
                }
            }
            .padding(.leading, 10).padding(.trailing, 6)
            .directorySelection(highlight)
            if show {
                ForEach(children) { child in
                    childLine(child, key: key)
                }
                if partial || children.count < count {
                    Button("显示更多") { chrome.closeDrawer(); page.childrenOf = topic }
                        .frame(minHeight: 44).padding(.leading, 32)
                }
            } else if selected, let id = self.selected, id != topic.id, let child = page.directory.topics[id] {
                childLine(child, key: key)
            }
        }
        .padding(.leading, 32)
    }

    private func childLine(_ child: HomeTopic, key: String) -> some View {
        let highlight = !key.hasPrefix("pin.") && selected == child.id
        return destination(child, selected: highlight, id: "directory.child." + key + "." + child.id)
            .padding(.leading, 10).padding(.trailing, 8)
            .directorySelection(highlight)
            .padding(.leading, 20)
    }

    private func destination(_ topic: HomeTopic, selected: Bool, id: String) -> some View {
        let owner = page.owner
        return Button {
            guard owner == model.homePlace, let current = page.directory.topics[topic.id],
                  !model.hidden.contains(topic.id) else { return }
            chrome.closeDrawer()
            if self.selected != current.id { model.open(current.item) }
        } label: {
            HStack(spacing: 6) {
                SourceMark(app: topic.item.app, size: 16)
                Text(verbatim: topic.title).font(.subheadline.weight(selected || topic.unread ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if topic.status != .quiet { HomeIndicator(topic: topic, compact: true) }
                else if topic.unread { Circle().frame(width: 6, height: 6) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: model.catalog.name(topic.item.app) + " " + topic.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}
