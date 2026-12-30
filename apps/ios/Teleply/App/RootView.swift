import Combine
import StoreKit
import SwiftUI
import TeleplyIsland
import TeleplyModel
import TeleplyState
import UIKit

/// The window: the opening pages (spec 4.8) or the workspace (the list with the conversation pushed on it, the
/// sidebar over them), with 设置 as a sheet from anywhere. The appearance follows 外观. On an iPad whose window is
/// wide enough the workspace is two columns: the list on the left, the conversation on the right (the view tells the
/// model with [AppModel.setSideBySide], so the list keeps being read there).
struct RootView: View {
    let model: AppModel
    @State private var chrome = Chrome()
    @State private var incoming = IncomingMedia()
    @Environment(\.scenePhase) private var scenePhase
    /// The App Store's own rating prompt (12-04, ReviewPrompt): Apple decides whether it shows.
    @Environment(\.requestReview) private var requestReview
    /// 调试用: show the app as if the window were narrow (a developer switch, or the screenshot tour's launch
    /// argument `-TeleplyForceNarrow`). Always false in a release build.
    @AppStorage("TeleplyForceNarrow") private var forceNarrowSetting = false
    /// 11-27 (design §11.1): 对话列表收起 on an iPad. Kept by the phone, so the next launch opens the same way; only
    /// a wide window with a conversation open applies it (ListColumnLayout).
    @AppStorage("TeleplyListCollapsed") private var listCollapsed = false
    /// 开发者选项 → 用旧界面: the list and the conversation as they were before the phone's own first page.
    @AppStorage("TeleplyLookOld") private var oldLook = false
    /// The one thing held down in this window (Hold/HoldStage.swift).
    @State private var hold = HoldStage()
    @AppStorage("teleply.home.type") private var textScale = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    private var adjustedType: DynamicTypeSize {
        let sizes = DynamicTypeSize.allCases
        guard !typeSize.isAccessibilitySize, let index = sizes.firstIndex(of: typeSize) else { return typeSize }
        return sizes[min(sizes.count - 1, max(0, index + textScale - 1))]
    }

    @State private var startedRecordingDemo = false
    @State private var presentingIntro = false
    @AppStorage("guide.intro") private var introSeen = false
    @AppStorage("guide.signedIn") private var signedInBefore = false

    private var forceNarrow: Bool {
        #if DEBUG
        // A debug build's switch stays behind: a TestFlight or App Store build must never open as a narrow column.
        return forceNarrowSetting || LaunchOptions.forceNarrow
        #else
        return false
        #endif
    }

    /// The phone's own first page and black bar (docs/ios-desk/design.md §1). An older computer has nothing to fill it with.
    private var newLook: Bool { !oldLook && !LaunchOptions.oldLook && model.carriesHome }

    private enum Page: Hashable { case launch, login, devices, workspace }

    /// Below this width an iPad window shows one page at a time, as the phone does. iPad mini portrait is about 744
    /// points and already two columns; a half or third of the screen is narrower and stays one.
    private static let columnsFrom: CGFloat = 700
    /// The narrow preview's width, about a phone's.
    private static let narrowPreview: CGFloat = 480

    private var page: Page {
        switch model.screen {
        case .launch: return .launch
        case .login: return .login
        case .devices: return .devices
        case .chats, .reading: return .workspace
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = isWide(for: geometry.size.width)
            content(wide: wide, windowWidth: geometry.size.width, windowControlsInset: WindowControls.inset)
                .environment(\.slideInsets, geometry.safeAreaInsets)
                // The model runs the list's 10 s read beside an open conversation only in this mode.
                .onChange(of: wide, initial: true) { _, on in model.setSideBySide(on) }
                .frame(maxWidth: forceNarrow ? Self.narrowPreview : .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            (newLook && page == .workspace ? HomeInk.under : Palette.page).ignoresSafeArea()
        }
    }

    /// Two columns are an iPad's, and only from [columnsFrom] on; an iPhone, portrait or landscape, always stays on
    /// the page it showed before.
    private func isWide(for width: CGFloat) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && width >= Self.columnsFrom && !forceNarrow
    }

    @ViewBuilder
    private func content(wide: Bool, windowWidth: CGFloat, windowControlsInset: CGFloat) -> some View {
        ZStack {
            switch page {
            case .launch: LaunchView()
            case .login:
                if presentingIntro || Onboarding.introduction(seen: introSeen, signedInBefore: signedInBefore || !model.scope.isEmpty,
                                           preview: LaunchOptions.skipsGuidance || model.fixture) {
                    if model.busy { LaunchView() }
                    else {
                        Introduction(model: model) { presentingIntro = false }
                            .onAppear { presentingIntro = true; introSeen = true }
                    }
                } else { LoginView(model: model) }
            case .devices: DevicesView(model: model)
            case .workspace:
                WorkspaceView(model: model, wide: wide, windowWidth: windowWidth, windowControlsInset: windowControlsInset,
                              listCollapsed: $listCollapsed)
                    .overlay { if newLook { HoldLayer(model: model) } }
                    .environment(\.newLook, newLook)
                    .environment(hold)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // The new main page has it under its head (MainPage).
            if model.onlyExample && !(newLook && page == .workspace) {
                HStack {
                    Text("这是示例，装好电脑端就能连你自己的电脑").font(.footnote)
                    Spacer()
                    Button("去登录") { model.leaveDemoForLogin() }
                }
                .padding().background(.thinMaterial)
            }
        }
        .onChange(of: model.device?.id, initial: true) {
            if model.device != nil { DeviceSelectionHistory.record(model) }
        }
        .onChange(of: model.account != nil, initial: true) {
            if model.account != nil && !model.fixture { signedInBefore = true }
        }
        .animation(.easeOut(duration: 0.2), value: page)
        .overlay(alignment: .top) { SpeedToast() }
        .environment(chrome)
        .sheet(isPresented: $chrome.settings) {
            SettingsView(model: model)
                .environment(chrome)
                .preferredColorScheme(colorScheme)
        }
        .modifier(QuickActionHost(model: model, chrome: chrome, incoming: incoming))
        .modifier(VoiceCapsuleHost())
        .environment(incoming)
        .task {
            #if DEBUG
            if LaunchOptions.usesDemo {
                try? incoming.prepareFixture()
                guard incoming.isDemo else { return }
            }
            #endif
            incoming.news = { [weak model] in model?.lookForShared() }
            incoming.scan()
        }
        .dynamicTypeSize(adjustedType)
        .preferredColorScheme(colorScheme)
        // Only a real move to the background stops the live connection; Control Center pulled down for a
        // moment (inactive) keeps it (plan: 真正退到后台才断开).
        .onChange(of: scenePhase, initial: true) {
            switch scenePhase {
            case .active:
                model.activateScene()
                incoming.scan()
                model.retryPushOnForeground()
                Task { await launchIsland() }
            case .inactive: leaveForShare()
            case .background:
                leaveForShare()
                model.setForeground(false)
            default: break
            }
        }
        .onChange(of: scenePhase, initial: true) {
            guard LaunchOptions.recordingDemo, scenePhase == .active, !startedRecordingDemo else { return }
            startedRecordingDemo = true
            model.openRecording(english: Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true,
                                card: LocalRecordingCard(), grant: BackgroundTime.begin)
        }
        .task { await launchIsland() }
        // A tap on the island opens teleply://open?d=…&a=…&c=… (handoff 5.3): only 遥应's own three ids are taken,
        // and the computer and source are checked once signed in.
        .onOpenURL { url in
            QuickActionCoordinator.shared.cancel()
            if let question = VoiceLink.session(url) { QuickActionCoordinator.shared.follow(question) }
            else if url.isFileURL { incoming.receive(url) }
            else if let target = PushTarget(url: url) {
                if !model.openRecordingLink(target) { model.openNotification(target) }
            } else if let target = IslandListTarget(url: url) { model.openIslandList(target) }
        }
        // A tapped notification waits for the launch or a sign-in (AppModel+Push); signed in, the account gets
        // this phone's 遥应通知 again when it is wanted.
        .following(model.busy) { _, _ in model.resumeNotification() }
        // Three replies or approvals got through (ReviewPrompt): a moment later, so the status line that says so is
        // read first, the App Store is asked once for this version. Never in the demo, the tours or a recording.
        .onChange(of: model.review.due) { _, due in
            guard due, !LaunchOptions.skipsGuidance else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard model.review.due, scenePhase == .active else { return }
                requestReview()
                model.review.shown()
            }
        }
        .onChange(of: model.screen) { before, now in
            model.resumeNotification()
            if before == .launch || before == .login { model.pushSync() }
            // 退出登录 took what waited with it.
            if now == .login { incoming.scan() }
            Task { await launchIsland() }
        }
    }

    /// What the page in the system's share sheet begins with, written before another app is in front. It is there at once then, also after
    /// a short visit here to sign in.
    private func leaveForShare() {
        let done = BackgroundTime.begin {}
        Task {
            await Task.detached { KeychainVault().share() }.value
            await model.leaveDesk()
            done()
        }
    }

    private func launchIsland() async {
        guard model.recording == nil else { return }
        await model.islandLaunch()
    }

    private var colorScheme: ColorScheme? {
        if let forced = LaunchOptions.colorScheme { return forced }
        switch model.theme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

/// The list as the root of a navigation stack and the open conversation pushed on it, so the system back button
/// and the swipe back work (spec 4.3). The stack follows the model: reading pushes, leaving pops. 新建对话 comes up over
/// either. In a wide window on an iPad the list and the conversation stand side by side instead, each in its own place:
/// the list column on the left, the conversation (and a file or 本轮差异 over it) in a stack on the right. The list column
/// can be slid away (11-27): the conversation then has the window, and a button in its title bar brings the list back.
private struct WorkspaceView: View {
    let model: AppModel
    /// The window is wide enough for both columns.
    let wide: Bool
    /// The window's width, which sizes the list column.
    let windowWidth: CGFloat
    /// Room the window's own controls take at the top-left (iPadOS 26); 0 on a phone or full screen.
    let windowControlsInset: CGFloat
    /// 对话列表收起 (11-27), kept by the window (RootView); only a wide window with a conversation open applies it.
    @Binding var listCollapsed: Bool
    @Environment(\.newLook) private var newLook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch (newLook, wide) {
            case (true, _):
                // One feed for both, so turning an iPad keeps the filter, the search and what is unfolded.
                Group {
                    if wide { sideBySide }
                    else { DirectoryHost(model: model, inset: windowControlsInset) { firstPage } }
                }
                .modifier(HomeFeed(model: model))
            case (false, true): columns
            case (false, false): single
            }
        }
        .modifier(MadePresentation(model: model))
        .modifier(NotificationGuide(model: model))
        .safeAreaInset(edge: .top, spacing: 0) {
            // The new pages have them under their heads: from out here they lay over the way to the list (12-30).
            if !newLook, !newShown.wrappedValue { IncomingStrip(model: model, place: model.screen == .reading ? .conversation : .main) }
        }
        .modifier(NewPanelHost(model: model, shown: newShown))
    }

    /// One page at a time: exactly the way a phone shows the list and the conversation pushed on it.
    private var single: some View {
        DrawerHost(model: model, enabled: model.screen == .chats, windowControlsInset: windowControlsInset) {
            NavigationStack(path: path) {
                ChatListView(model: model, windowControlsInset: windowControlsInset)
                    .navigationDestination(for: WorkspaceRoute.self) { route in destination(route) }
            }
        }
    }

    /// The list lies under the whole stack and slides it aside, preserving both scroll positions.
    private var firstPage: some View {
        NavigationStack(path: path) {
            MainPage(model: model, inset: windowControlsInset)
                .navigationDestination(for: WorkspaceRoute.self) { route in destination(route) }
        }
    }

    /// The list on the left, the conversation on the right. The list keeps its own width and its state and is slid
    /// off the window's left edge when folded (11-27), so its scroll position and the words in its search survive;
    /// the conversation's leading room goes with it, the two meeting at the same 1 pt line until the list is gone.
    /// Pulling the sidebar out stays the list page's gesture, so it cannot fight the conversation's swipe back.
    private var columns: some View {
        DrawerHost(model: model, enabled: model.screen == .chats, windowControlsInset: windowControlsInset) { sideBySide }
    }

    private var sideBySide: some View {
        ZStack(alignment: .leading) {
            NavigationStack(path: path) {
                Group {
                    if newLook { MainPage(model: model, inset: column.listShown ? 0 : windowControlsInset, beside: true) }
                    else { WidePlaceholder() }
                }
                .navigationDestination(for: WorkspaceRoute.self) { route in destination(route) }
            }
            .padding(.leading, column.listShown ? columnWidth + 1 : 0)
            HStack(spacing: 0) {
                Group {
                    if newLook {
                        LeftList(model: model, inset: windowControlsInset, column: true)
                    } else {
                        ChatListView(model: model, windowControlsInset: windowControlsInset)
                    }
                }
                .frame(width: columnWidth)
                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1)
            }
            .frame(maxHeight: .infinity)
            .offset(x: column.listShown ? 0 : -(columnWidth + 1))
            .opacity(column.listShown ? 1 : 0)
            .allowsHitTesting(column.listShown)
            .accessibilityHidden(!column.listShown)
        }
        // 0.25 s each way; with Reduce Motion it is a switch, not a slide (design §11.1.3).
        .animation(foldAnimation, value: column.listShown)
        .environment(\.homeBeside, newLook && column.listShown)
    }

    /// The list's slide: 0.25 s of ease in and out, or no motion at all when the system asks for less.
    private var foldAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.25)
    }

    /// Where the list and its fold button stand (design §11.1): folded only in a wide window with a conversation open.
    private var column: ListColumnLayout {
        listColumnLayout(wide: wide, setting: listCollapsed, screen: model.screen)
    }

    /// 320 points is the sidebar's own width, and enough for the list's title bar and rows; 380 at most, so the
    /// conversation keeps the room.
    private var columnWidth: CGFloat { min(380, max(320, windowWidth * 0.36)) }

    @ViewBuilder
    private func destination(_ route: WorkspaceRoute) -> some View {
        switch route {
        case .reading:
            ConversationView(model: model, wide: wide, listCollapsed: $listCollapsed)
                // Two columns have no page to go back to: another row on the left replaces this one.
                .navigationBarBackButtonHidden(wide || newLook)
        case .detail:
            DetailPage(model: model)
        }
    }

    /// A file's page and 本轮差异 are pushed over the conversation (spec 4.5): the system back leaves them.
    private var path: Binding<[WorkspaceRoute]> {
        Binding(get: {
            guard model.screen == .reading else { return [] }
            return ["file", "diff"].contains(model.workspace.pane ?? "") ? [.reading, .detail] : [.reading]
        }, set: { routes in
            if routes.isEmpty, model.screen == .reading {
                model.back()
            } else if routes.count == 1, ["file", "diff"].contains(model.workspace.pane ?? "") {
                model.workspace.close()
            }
        })
    }

    /// Up while the workspace holds the panel open, and while a source switch inside it binds another source.
    private var newShown: Binding<Bool> {
        Binding(get: { model.panelUp },
                set: { shown in
                    guard !shown else { return }
                    model.workspace.close()
                    model.consumeNew()
                })
    }
}

extension AppModel {
    /// Somebody only looks round, without a computer.
    var onlyExample: Bool { fixture && recording == nil && (!LaunchOptions.skipsGuidance || LaunchOptions.exampleNote) }
    /// The panel of a new conversation is up, and has the files that wait in it.
    var panelUp: Bool { workspace.pane == "new" || pendingNew?.switching == true }
}

/// The right column with no conversation open: a quiet place, not a blank page.
private struct WidePlaceholder: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Palette.muted)
            Text("从左边选一个对话")
                .bodyFont()
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.page)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum WorkspaceRoute: Hashable {
    case reading
    case detail
}

/// The page pushed over the conversation: a file or 本轮差异, whichever the workspace holds.
private struct DetailPage: View {
    let model: AppModel

    var body: some View {
        if model.workspace.pane == "diff" {
            DiffPage(model: model)
        } else {
            FilePage(model: model)
        }
    }
}
