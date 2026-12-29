import SwiftUI
import TeleplyModel
import TeleplyState

/// The list on the left: under the page of a phone, a column of its own on an iPad.
struct LeftList: View {
    let model: AppModel
    var inset: CGFloat = 0
    var column = false

    @Environment(HomeState.self) private var page
    @Environment(Chrome.self) private var chrome
    @Environment(HoldStage.self) private var stage
    @Environment(MadeOpening.self) private var opening
    @Environment(\.homeBeside) private var beside
    @Environment(\.slideInsets) private var edges
    @Environment(\.accessibilityReduceMotion) private var still

    @State private var expanded: Set<String> = []
    @State private var pinned = false
    @State private var unfolded: Set<String> = []
    @State private var loading: Set<String> = []
    @State private var archive = false
    @State private var placed = false
    /// The pencil was tapped, and what is written in the open conversation is still being kept.
    @State private var leaving = false

    private var open: Bool { column || chrome.drawer }
    private var foot: CGFloat { edges.bottom == 0 ? 14 : 5 }
    private var motion: Animation? { still ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.34) }

    private enum Place: String { case recent, pin, chat }
    private var selected: String? { model.screen == .reading ? model.chat.map { rowKey($0) } : nil }
    private var root: String? { selected.map { page.directory.roots[$0] ?? $0 } }
    private var lit: Place? {
        guard let root else { return nil }
        if page.recentOpen, page.recent.contains(where: { $0.id == root }) { return .recent }
        return page.folders.contains { $0.topics.contains { $0.id == root } } ? .chat : nil
    }

    private struct Standing: Equatable {
        let selected: String?
        let open: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { scroll in
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        if page.searching {
                            HomeSearchBox(state: page).padding(.leading, inset)
                            HomeSearch(model: model)
                        } else {
                            head(scroll, sources: page.sources(model))
                            list
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    if !page.searching { HomeFog(foot: foot) }
                    if page.quick == .usage && open {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture(perform: stage.tap { show(nil) })
                            .accessibilityHidden(true)
                    }
                    bottom
                    if page.quick == .usage && open {
                        let tallest = max(160, proxy.size.height - foot - 125)
                        DirectoryUsage(model: model)
                            .frame(maxHeight: tallest, alignment: .bottom)
                            .padding(.horizontal, 10).padding(.bottom, foot + 63)
                            .accessibilityIdentifier("directory.usage.panel")
                            .transition(usageTransition(width: proxy.size.width, height: tallest + foot + 63))
                    }
                    if page.quick == .settings && open { HomeQuickPanel(model: model) }
                }
                .task(id: Standing(selected: selected, open: chrome.drawer)) {
                    if chrome.drawer {
                        if !placed { settle(scroll) }
                    } else {
                        placed = false
                        // The page still slides over it.
                        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                        settle(scroll)
                    }
                }
            }
        }
        .background(HomeInk.under.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: page.typing == .list || page.searching ? [] : .bottom)
        .sheet(isPresented: $archive) { NavigationStack { ArchivedView(model: model) } }
        .modifier(ListTryInside(open: open))
        .accessibilityElement(children: (ListTry.way == 2 || ListTry.way == 5) && !open ? .ignore : .contain)
        .accessibilityIdentifier("drawer")
        .accessibilityAction(.escape) { chrome.closeDrawer() }
        .onChange(of: model.homePlace) {
            expanded = []
            pinned = false
            unfolded = []
            loading = []
            archive = false
            placed = false
        }
        .task(id: open) {
            guard open else { return }
            model.directoryQuota.refresh(model)
            while !Task.isCancelled {
                await model.refreshDevicePresence()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .onChange(of: open && model.desk.on, initial: true) { _, ready in
            if ready { model.desk.show(400) }
        }
    }

    private func settle(_ scroll: ScrollViewProxy) {
        placed = true
        guard let root, lit == .chat, let topic = page.directory.topics[root] else {
            if !column { scroll.scrollTo("top", anchor: .top) }
            return
        }
        expanded.insert(topic.project)
        Task { @MainActor in
            await Task.yield()
            scroll.scrollTo(Place.chat.rawValue + "." + root, anchor: column ? nil : .center)
        }
    }

    @ViewBuilder private func head(_ scroll: ScrollViewProxy, sources: [String]) -> some View {
        HStack(spacing: 0) {
            ComputerMenu(model: model).frame(maxWidth: 252, alignment: .leading)
                .padding(.leading, 16 + inset)
            Spacer(minLength: 0)
            Button(action: stage.tap { page.searching = true }) {
                Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("搜索")
            .accessibilityIdentifier("directory.search")
            .holdToSay(after: 0.38) { _ in
                HoldTarget(id: "find", what: nil, name: L("搜索"), heard: { page.find = $0; page.searching = true })
            }
            if sources.count >= 2 {
                Button(action: stage.tap { withAnimation(motion) { page.sifting.toggle() } }) {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(page.filter.on ? Color.black : HomeInk.text)
                        .frame(width: 44, height: 44)
                        .background {
                            Circle().fill(Gilt.gold).frame(width: 40, height: 40)
                                .scaleEffect(page.filter.on ? 1 : 0.6).opacity(page.filter.on ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("只看哪几家")
                .accessibilityIdentifier("directory.filter")
            }
        }
        .font(.system(size: 19, weight: .medium)).foregroundStyle(HomeInk.text)
        .buttonStyle(.plain)
        .padding(.trailing, 9).padding(.bottom, 6)
        if page.sifting && sources.count >= 2 {
            let marks = HStack(spacing: 14) {
                ForEach(sources, id: \.self) { app in source(app, scroll: scroll) }
            }
            ViewThatFits(in: .horizontal) {
                marks.fixedSize().padding(.trailing, 20)
                ScrollView(.horizontal) { marks.padding(.trailing, 20).padding(.bottom, 2) }
                    .frame(height: 46).scrollIndicators(.hidden)
            }
            .padding(.top, 1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: 57, alignment: .top)
            .transition(still ? .opacity : .offset(y: -12).combined(with: .opacity))
        }
    }

    private func source(_ app: String, scroll: ScrollViewProxy) -> some View {
        let chosen = page.filter.lit.contains(app)
        return Button(action: stage.tap {
            withAnimation(motion) { page.tapSource(app) }
            scroll.scrollTo("top", anchor: .top)
        }) {
            SourceMark(app: app, size: 22)
                .opacity(page.filter.on && !chosen ? 0.34 : 1)
                .frame(width: 44, height: 44)
                .background(chosen ? Look.pair(0xF9F0D2, 0x372E10) : Look.pair(0xFBFBFA, 0x282724), in: Circle())
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 17, height: 17).background(Gilt.gold, in: Circle())
                        .scaleEffect(chosen ? 1 : 0).offset(x: 2, y: 2)
                        // The system says "selected" for this symbol, even while it cannot be seen.
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: model.catalog.name(app)))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("directory.source." + app)
    }

    private var list: some View {
        let data = page.directory
        let highlight = lit
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 0).id("top")
                heading(L("最近"), expanded: page.recentOpen, toggle: { page.recentOpen.toggle() }) {
                    Image(systemName: "clock")
                }
                .accessibilityIdentifier("directory.recent")
                if page.recentOpen {
                    ForEach(page.recent) { topic in line(topic, .recent, highlight) }
                }
                heading(L("置顶"), expanded: pinned, toggle: { pinned.toggle() }) {
                    Image(systemName: "pin")
                }
                .foregroundStyle(page.pins.isEmpty ? HomeInk.dim : HomeInk.text)
                .disabled(page.pins.isEmpty)
                .accessibilityIdentifier("directory.pins")
                .padding(.top, page.recentOpen ? 8 : 0)
                if pinned {
                    ForEach(page.pins) { topic in line(topic, .pin, highlight) }
                }
                ForEach(page.folders) { section in
                    let shown = expanded.contains(section.id)
                    folder(section, shown: shown)
                    if shown {
                        ForEach(section.topics) { topic in line(topic, .chat, highlight) }
                    }
                }
                if let selected, data.topics[selected] == nil, let chat = model.chat,
                   page.allows(chat.app.isEmpty ? model.app : chat.app) {
                    HStack(spacing: 6) {
                        SourceMark(app: chat.app.isEmpty ? model.app : chat.app, size: 16)
                        Text(verbatim: chat.title).lineLimit(1).bold()
                    }
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .directorySelection(true).padding(.leading, 32)
                    .accessibilityAddTraits(.isSelected)
                }
                MoreHomeRows(model: model)
            }
            .foregroundStyle(HomeInk.text).buttonStyle(.plain)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, foot + 128, for: .scrollContent)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                Color.black
            }
        }
        .overlay {
            if data.topics.isEmpty && data.jobs.isEmpty && data.partial.isEmpty && !HomeNotes(model: model).shown {
                Group {
                    if model.homeFromMemory { DelayedProgressLine(busy: true) }
                    else { ContentUnavailableView("还没有对话", systemImage: "bubble.left") }
                }
                .allowsHitTesting(false)
            }
        }
        .onScrollPhaseChange { _, phase in page.scrolling = phase != .idle }
        .onDisappear { page.scrolling = false }
    }

    private func heading<Icon: View>(_ title: String, expanded: Bool, project: Bool = false,
                                     toggle: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: stage.tap { withAnimation(motion) { toggle() } }) {
            HStack(spacing: 12) {
                icon().frame(width: 22)
                Text(verbatim: title).scaledFont(17, project ? .semibold : .regular).lineLimit(1)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: L(expanded ? "已展开" : "已折叠")))
    }

    private func folder(_ section: HomeSection, shown: Bool) -> some View {
        heading(homeHeading(section.id), expanded: shown, project: true, toggle: {
            if shown { expanded.remove(section.id) } else { expanded.insert(section.id) }
        }) {
            if shown { OpenedFolderIcon() } else { Image(systemName: "folder") }
        }
        .holdToRun(Labels.pick("在这里新建对话", english: "New conversation here")) { begin(in: section.id) }
        .padding(.top, 8)
    }

    /// A project was held: a new conversation in its folder, with whoever worked there last, unless the list leaves that one out
    /// or it cannot begin one like that.
    private func begin(in project: String) {
        guard !model.expired, model.pendingNew == nil, model.workspace.pane == nil else { return }
        let own = (page.directory.folders.first { $0.id == project }?.topics ?? []).sorted { $0.at > $1.at }
        let app = own.map(\.item.app).first { app in
            model.sideChatApps.contains(app) && page.allows(app) && (!project.isEmpty || model.catalog.caps(app).newProjectless)
        }
        let known = own + own.flatMap { page.directory.children[$0.id] ?? [] }
        let places = known.compactMap { $0.record?.cwd }.filter { !$0.isEmpty }
        chrome.newFromBox = false
        chrome.newEntry = .write
        chrome.closeDrawer()
        if !behind({ model.startIn(.project(project, places: places), app: app ?? model.app) }) { chrome.newEntry = nil }
    }

    /// Under the list the page is changed at once; only the list itself slides away.
    private func behind<Result>(_ change: () -> Result) -> Result {
        var quiet = Transaction()
        quiet.disablesAnimations = !column
        return withTransaction(quiet, change)
    }

    /// The pencil: to the main page, whose draft then belongs to the same assistant.
    private func beginNew() {
        guard !leaving, !stage.dictating, !model.expired, model.workspace.pane == nil else { return }
        show(nil)
        guard model.screen == .reading else { return chrome.closeDrawer() }
        let chat = model.chat?.id
        leaving = true
        dismissHomeKeyboard()
        page.rest()
        Task { @MainActor in
            defer { leaving = false }
            // Let the IME commit any marked text before the workspace goes back to the new draft.
            await Task.yield()
            await model.conversation.flushDraft()
            guard model.screen == .reading, model.chat?.id == chat else { return }
            chrome.closeDrawer()
            behind { model.back() }
        }
    }

    // Copies in recent, pins and projects unfold independently.
    @ViewBuilder private func line(_ topic: HomeTopic, _ place: Place, _ highlight: Place?) -> some View {
        let key = place.rawValue + "." + topic.id
        let children = page.directory.children[topic.id] ?? []
        let count = max(children.count, topic.childCount)
        let more = count > children.count || page.directory.partial.contains { $0.id == topic.row?.id }
        let shown = unfolded.contains(key)
        let current = highlight == place && root == topic.id
        let bright = current && selected == topic.id
        let active = topic.status != .quiet ? topic : (shown ? nil : page.directory.childActivity[topic.id])
        HStack(spacing: 0) {
            destination(topic, active: active, bright: bright, id: "directory." + key)
            if count > 0 || more {
                Button(action: stage.tap {
                    toggle(topic, key: key, more: more)
                }) {
                    Group {
                        if count > 0 { Text(verbatim: String(count)).monospacedDigit() }
                        else { Image(systemName: "ellipsis") }
                    }
                    .scaledFont(14, shown ? .semibold : .medium)
                    .foregroundStyle(shown ? HomeInk.text : HomeInk.dim)
                    .frame(minWidth: 18, minHeight: 44, alignment: .trailing)
                    .padding(.leading, 12).padding(.trailing, 20)
                    .contentShape(Rectangle())
                }
                .fixedSize()
                .accessibilityIdentifier("home.unfold." + (place == .chat ? topic.id : key))
                .accessibilityLabel(Text(verbatim: LF("%lld 个子任务", count)))
                .accessibilityValue(Text(verbatim: L(shown ? "已展开" : "已折叠")))
            }
        }
        .padding(.trailing, count == 0 && !more ? 20 : 0)
        .directorySelection(bright)
        .padding(.leading, 32)
        .id(key)
        if shown {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(children) { child in
                    childLine(child, bright: current && selected == child.id)
                }
                if loading.contains(key) {
                    if children.isEmpty { ProgressView().frame(maxWidth: .infinity, minHeight: 40) }
                } else if more {
                    Button(action: stage.tap { page.childrenOf = topic }) {
                        Text("显示更多").foregroundStyle(HomeInk.dim)
                            .padding(.leading, 64)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                }
            }
            .padding(.bottom, 6)
        } else if current, let selected, selected != topic.id, let child = page.directory.topics[selected] {
            childLine(child, bright: true)
        }
    }

    private func toggle(_ topic: HomeTopic, key: String, more: Bool) {
        let shown = unfolded.contains(key)
        withAnimation(motion) {
            if shown { unfolded.remove(key) } else { unfolded.insert(key) }
        }
        guard !shown, more, let row = topic.row, loading.insert(key).inserted else { return }
        let owner = page.owner
        Task {
            await page.fetch(row, model: model)
            if owner == page.owner { loading.remove(key) }
        }
    }

    private func childLine(_ child: HomeTopic, bright: Bool) -> some View {
        destination(child, active: child, bright: bright, id: "directory.child." + child.id, child: true)
            .directorySelection(bright)
            .padding(.leading, 32)
    }

    private func destination(_ topic: HomeTopic, active: HomeTopic?, bright: Bool, id: String, child: Bool = false) -> some View {
        let owner = page.owner
        return Button(action: stage.tap {
            guard owner == model.homePlace, let current = page.directory.topics[topic.id],
                  !model.hidden.contains(topic.id) else { return }
            chrome.closeDrawer()
            if selected != current.id { model.open(current.item) }
        }) {
            HStack(spacing: 6) {
                SourceMark(app: topic.item.app, size: child ? 15 : 16)
                Text(verbatim: topic.title).scaledFont(15, bright || topic.unread ? .semibold : .regular)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let mark = active?.mark {
                        StateSign(mark: mark, part: active?.record?.part)
                    } else if child {
                        Text(verbatim: DeskWords.clock(topic.at, now: model.desk.clock))
                            .scaledFont(13.5).monospacedDigit().foregroundStyle(HomeInk.dim).fixedSize()
                    } else if topic.unread {
                        StateSign(mark: .unread)
                    }
                }
                .padding(.leading, 2)
            }
            .padding(.leading, child ? 32 : 10).padding(.trailing, child ? 20 : 0)
            .frame(maxWidth: .infinity, minHeight: child ? 40 : 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: spokenName(topic, waiting: active?.status == .waiting)))
        .accessibilityAddTraits(bright ? .isSelected : [])
        .accessibilityIdentifier(id)
        .holdToSay(after: 0.38) { _ in homeTarget(topic, model, page, opening) }
    }

    private func spokenName(_ topic: HomeTopic, waiting: Bool) -> String {
        let name = model.catalog.name(topic.item.app) + " " + topic.title
        if waiting { return LF("%@，等你回答", name) }
        if topic.unread { return LF("%@，做完了，还没看", name) }
        return name
    }

    private var bottom: some View {
        VStack(spacing: 0) {
            SpokenBar(model: model, place: .list)
            if !page.searching && spokenStand(model, stage, page, at: .list, beside: beside) != .card {
                HStack(spacing: 10) {
                    if DirectoryUsage.any(model) {
                        GiltDisc(symbol: "gauge.with.dots.needle.33percent", label: L("用量"), active: page.quick == .usage,
                                 size: 50, action: stage.tap { show(page.quick == .usage ? nil : .usage) })
                            .accessibilityIdentifier("directory.usage")
                    }
                    GiltDisc(symbol: "archivebox", label: L("归档"), size: 50, action: stage.tap {
                        show(nil)
                        archive = true
                    })
                    .accessibilityIdentifier("directory.archive")
                    Spacer()
                    // Beside the main page of an iPad there is nothing to go back from.
                    if !column || model.screen != .chats {
                        GiltDisc(symbol: "square.and.pencil", label: L("新建对话"), size: 50, action: stage.tap(beginNew))
                            .disabled(leaving || model.expired)
                            .accessibilityIdentifier("directory.new")
                    }
                    GiltDisc(symbol: "gearshape", label: L("设置"), size: 50, action: stage.tap { show(.settings) })
                        .accessibilityIdentifier("directory.settings")
                }
                .padding(.horizontal, 18).padding(.bottom, foot + 1)
            }
        }
    }

    /// Out of its button and back into it: the button's middle is 43 from the left and [foot] + 26 above the lower edge.
    private func usageTransition(width: CGFloat, height: CGFloat) -> AnyTransition {
        let button = UnitPoint(x: 43 / max(1, width), y: 1 - (foot + 26) / max(1, height))
        return still ? .opacity : .scale(scale: 0.12, anchor: button).combined(with: .opacity)
    }

    private func show(_ panel: HomePanel?) {
        let duration = panel == .usage ? 0.37 : 0.34
        let curve = Animation.timingCurve(0.22, 0.8, 0.24, 1, duration: duration)
        withAnimation(still && page.quick != .usage && panel != .usage ? nil : curve) { page.quick = panel }
    }
}
