import StoreKit
import SwiftUI
import TeleplyDemo
import TeleplyModel
import TeleplyState
import UIKit

/// 设置 (spec 4.6; Android SettingsScreen): a full sheet with deeper pages in it. Only what users set, top to bottom:
/// 对话 (已归档对话), 外观, 手机通知, 语音输入, the system permissions, 账号 (with 删除账号), 关于遥应 (with 隐私政策);
/// 开发者选项 at the bottom holds the service address, the local demo and diagnostics. Without a computer there is no 对话,
/// 手机通知 or 语音输入.
struct SettingsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    /// Teleply's privacy policy, on its website (also linked under the web account page).
    static let privacyPolicy = URL(string: "https://pocketagentdesk.com/privacy")!

    /// 用量's row: the old three alone keep the old words; another assistant that offers `usage` means the page also
    /// has its section, so the row just says 用量.
    private var usageTitle: String {
        let others = model.catalog.agents.contains { !$0.legacy && $0.caps.usage }
        return others ? L("用量") : L("Codex 和 Claude 的用量")
    }

    var body: some View {
        NavigationStack {
            List {
                if model.device != nil {
                    Section("对话") {
                        NavigationLink("已归档对话") { ArchivedView(model: model) }
                    }
                    .listRowBackground(Palette.controlFill)
                    // 11-17: Codex's and Claude's limits and when each resets, and one Codex reset from the phone.
                    Section("用量") {
                        NavigationLink(usageTitle) { UsageView(model: model) }
                    }
                    .listRowBackground(Palette.controlFill)
                }
                Section {
                    Toggle("将跨助手指挥的对话折叠到主对话下", isOn: Binding(get: { model.groupDelegated }, set: model.setGroupDelegated))
                    Toggle("自动从记录识别第三方调度器", isOn: Binding(get: { model.delegationInfer ?? false }, set: { enabled in
                        Task { await model.setDelegationInfer(enabled) }
                    }))
                    .disabled(model.device == nil || model.delegationInferBusy || model.delegationInfer == nil)
                } header: {
                    Text("跨助手归类")
                } footer: {
                    VStack(alignment: .leading) {
                        Text("电脑会从记录中识别第三方调度器建立的指挥关系。")
                        if let error = model.delegationError {
                            Text(L(error)).foregroundStyle(Palette.danger)
                            Button("重试") { Task { await model.loadDelegationSettings() } }
                        }
                    }
                }
                .listRowBackground(Palette.controlFill)
                Section("外观") {
                    AppearanceChoice(selection: model.theme) { model.setAppearance($0) }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                if model.device != nil {
                    NotifySection(model: model)
                    VoiceSection(model: model)
                }
                PermissionSection()
                if model.account != nil {
                    Section("账号") {
                        Button("我的电脑") {
                            dismiss()
                            model.showComputers()
                        }
                        .foregroundStyle(Palette.ink)
                        if !model.fixture {
                            Button("退出登录", role: .destructive) {
                                dismiss()
                                model.logout()
                            }
                            Button("删除账号", role: .destructive) { deleting = true }
                        }
                    }
                    .listRowBackground(Palette.controlFill)
                }
                if !LaunchOptions.skipsGuidance {
                    NavigationLink("新手指引") { GuideSettings(model: model) }
                }
                Section("关于遥应") {
                    LabeledContent("遥应", value: AppVersion.short)
                    // Inside the app, not in Safari (App Review).
                    Button("隐私政策") { InAppBrowser.open(Self.privacyPolicy) }
                        .foregroundStyle(Palette.ink)
                    NavigationLink("开源组件") { LicencesView() }
                }
                .listRowBackground(Palette.controlFill)
                Section {
                    NavigationLink("开发者选项") { DeveloperView(model: model) }
                }
                .listRowBackground(Palette.controlFill)
            }
            .scrollContentBackground(.hidden)
            .background(Palette.page)
            .task(id: model.device?.id) { await model.loadDelegationSettings() }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
            // Once the account is gone, 设置 makes way for 登录 and its 账号已删除.
            .sheet(isPresented: $deleting, onDismiss: { if model.account == nil { dismiss() } }) {
                DeleteAccountSheet(model: model)
            }
        }
        .tint(Palette.accent)
        .presentationBackground(Palette.page)
        // A new service starts over like a fresh launch (spec 4.6): the sheet makes way for it.
        .onChange(of: model.origin) { dismiss() }
    }
}

/// 删除账号 (web account menu → 删除账号; App Review 5.1.1(v)): what goes and what stays, 当前密码, 取消 and 删除, in one
/// sheet. It stays up with the relay's words when the relay refuses (当前密码错误, 请在 N 秒后重试), keeping what was typed;
/// once the account is gone it closes, and 登录 says 账号已删除.
private struct DeleteAccountSheet: View {
    let model: AppModel
    @State private var password = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let forms = model.forms
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("账号、关联的邮箱、绑定的电脑和通知设置都会删除，不能恢复。电脑上的文件和对话不受影响。")
                        .bodyFont()
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    AccountField(label: "当前密码", text: $password, password: true, content: .password, submit: .done, onSubmit: delete)
                    if let error = forms.deleteError {
                        Text(LK(error))
                            .noteFont()
                            .foregroundStyle(Palette.danger)
                            .task(id: error) { AccessibilityNotification.Announcement(L(error)).post() }
                    }
                    HStack(spacing: 10) {
                        Button("取消") { dismiss() }
                            .buttonStyle(PillStyle())
                            .frame(maxWidth: .infinity)
                        Button(role: .destructive, action: delete) {
                            if forms.deleting { ProgressView() } else { Text("删除") }
                        }
                        .buttonStyle(PillStyle(kind: .danger))
                        .frame(maxWidth: .infinity)
                        .disabled(password.isEmpty || forms.deleting)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("删除账号？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                        .disabled(forms.deleting)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Palette.sheet)
        .interactiveDismissDisabled(forms.deleting)
        .onAppear { model.forms.deleteError = nil }
    }

    private func delete() {
        guard !password.isEmpty, !model.forms.deleting else { return }
        let typed = password
        Task {
            if await model.deleteAccount(password: typed) {
                password = ""
                dismiss()
            }
        }
    }
}

/// 开源组件: what the app is built from and where the marks come from (spec 11).
/// 外观 (web segmented choice; Android SegmentedChoice): one capsule track with a thumb that slides to the choice, each
/// choice as tall as a list row (user 10-28: "浅色深色的控件不够大，那个滑动按钮调大一些，跟常规切换的大小差不多即可").
private struct AppearanceChoice: View {
    let selection: String
    let choose: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @Namespace private var thumb
    private static let choices = [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.choices, id: \.0) { value, label in
                let chosen = value == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { choose(value) }
                } label: {
                    Text(label)
                        .font(.body.weight(chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? Palette.ink : Palette.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if chosen {
                                Capsule()
                                    .fill(scheme == .dark ? Color(red: 0x38 / 255, green: 0x38 / 255, blue: 0x3A / 255) : .white)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.1), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(Palette.controlFill, in: Capsule())
    }
}

private struct LicencesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Markdown 解析用苹果维护的 swift-markdown 0.9.0（Apache-2.0）和 swift-cmark 0.9.0（BSD-2-Clause）。Claude、DeepSeek 图形来自 Simple Icons（CC0），Codex 图形来自 SVG Logos（CC0）；这些标志归各自公司所有。")
                    .bodyFont()
                    .foregroundStyle(Palette.ink)
                Text("代码页用 highlight.js 11.12.0（BSD-3-Clause），许可证全文如下：")
                    .bodyFont()
                    .foregroundStyle(Palette.ink)
                Text(Self.highlightLicense)
                    .captionFont()
                    .foregroundStyle(Palette.muted)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Palette.page)
        .navigationTitle("开源组件")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static let highlightLicense = """
    BSD 3-Clause License

    Copyright (c) 2006, Ivan Sagalaev.
    All rights reserved.

    Redistribution and use in source and binary forms, with or without
    modification, are permitted provided that the following conditions are met:

    * Redistributions of source code must retain the above copyright notice, this
      list of conditions and the following disclaimer.

    * Redistributions in binary form must reproduce the above copyright notice,
      this list of conditions and the following disclaimer in the documentation
      and/or other materials provided with the distribution.

    * Neither the name of the copyright holder nor the names of its
      contributors may be used to endorse or promote products derived from
      this software without specific prior written permission.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
    AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
    IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
    DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
    FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
    DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
    SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
    CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
    OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
    OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
    """
}

/// 开发者选项 (spec 4.6; Android DeveloperScreen): for building and looking into problems, out of users' way. Where
/// the app connects, the local demo, 诊断测速, 诊断记录 and what this build is.
struct DeveloperView: View {
    let model: AppModel
    @Environment(Chrome.self) private var chrome
    @State private var speed = SpeedLog.shared
    @State private var verifiedSandbox = false
    @State private var network = DemoHolder.shared.network
    @State private var probing = false
    /// 11-17: the conversation page's probe line (ConversationView), for "reading above is pulled back to the bottom".
    @AppStorage("TeleplyScrollProbe") private var scrollProbe = false
    /// The window shown as if it were narrow (RootView), to check the one-page layout on an iPad.
    @AppStorage("TeleplyForceNarrow") private var forceNarrow = false

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ServiceAddressView(model: model)
                } label: {
                    LabeledContent("服务地址", value: model.fixture ? L("本地示例") : String(model.origin.header.dropFirst("https://".count)))
                }
                if !model.serverVersion.isEmpty {
                    LabeledContent("服务版本", value: model.serverVersion)
                }
            } header: {
                Text("服务")
            } footer: {
                Text("给开发和排查问题用，平常用不到。")
            }
            Section("本地示例") {
                if RecordingEntry.visible(debug: LaunchOptions.debugBuild, verifiedSandbox: verifiedSandbox) {
                    Button {
                        dismissAll()
                        model.openRecording(english: Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true,
                                            card: LocalRecordingCard(), grant: BackgroundTime.begin)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("录屏演示").foregroundStyle(Palette.ink)
                            Text("打开后锁屏，几秒后会来一个批准请求。").captionFont().foregroundStyle(Palette.muted)
                        }
                    }
                }
                if model.recording != nil {
                    Button("退出录屏演示") {
                        dismissAll()
                        model.relaunch()  // back to the account this phone was signed in to, like leaving the demo's 登录
                    }
                } else if model.fixture {
                    LabeledContent("正在使用本地示例", value: "固定数据")
                    Picker("示例网络", selection: $network) {
                        ForEach(DemoNetwork.allCases, id: \.self) { value in
                            Text(value.label).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: network) { DemoHolder.shared.network = network }
                } else {
                    Button {
                        dismissAll()
                        model.openDemo()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("打开本地示例").foregroundStyle(Palette.ink)
                            Text("固定数据，不连接真实服务").captionFont().foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
            // 0.6.0：开关已挪到 手机通知；这里只留试岛和排查用的按钮。
            Section {
                Button("试一下灵动岛") { Task { await model.islandDemo() } }
                    .disabled(model.island.working)
                Button("让中转改一下") { Task { await model.islandRelayTest() } }
                    .disabled(model.island.working || model.fixture)
                if model.island.demo != nil {
                    Button("关掉试的岛") { Task { await model.islandDemoEnd() } }
                        .disabled(model.island.working)
                }
                if model.island.enabled == false {
                    Text(L(islandUnavailable))
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                }
                if let note = model.island.note {
                    Text(L(note)).noteFont().foregroundStyle(Palette.muted)
                }
                // The sketch is of an iPhone's island; on an iPad it says nothing useful.
                if UIDevice.current.userInterfaceIdiom != .pad {
                    NavigationLink("灵动岛样子") { IslandPreviewPage() }
                }
            } header: {
                Text("灵动岛")
            } footer: {
                Text("岛出现在灵动岛、锁屏和待机显示里；锁屏上看卡片，灵动岛要解锁回桌面看。")
            }
            Section {
                Toggle("显示操作耗时", isOn: Binding(get: { speed.enabled }, set: { speed.setEnabled($0) }))
                Button("测一下连接") { probe() }
                    .disabled(!speed.enabled || probing || model.device == nil)
                Button("清空记录") { speed.clear() }
                    .disabled(speed.records.isEmpty)
                if !speed.records.isEmpty || speed.enabled {
                    Text(L(speed.records.isEmpty ? "暂无记录" : speed.records.joined(separator: "\n\n")))
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                }
            } header: {
                Text("诊断测速")
            }
            Section {
                Toggle("显示滚动诊断", isOn: $scrollProbe)
            } header: {
                Text("滚动诊断")
            } footer: {
                Text("对话页上方多一行黄字：是否跟着最新内容、离底部远近、手指在不在滑，以及刚才是什么把页面拉动了。查「往上翻被拉回底部」用，查完关掉。")
            }
            #if DEBUG
            // Only an iPad has a window wide enough to check this; the phone's page stays as it was.
            if UIDevice.current.userInterfaceIdiom == .pad {
                Section {
                    Toggle("按窄窗口显示", isOn: $forceNarrow)
                } header: {
                    Text("窗口")
                } footer: {
                    Text("把界面按手机宽度显示，检查窄窗口的列表和推出的对话。只在这个调试版里有。")
                }
            }
            #endif
            Section {
                NavigationLink("最近的请求") { RecordsView() }
                ShareLink(item: DiagnosticsExport(), preview: SharePreview("遥应诊断记录")) {
                    Text("导出诊断记录")
                }
            } header: {
                Text("诊断记录")
            } footer: {
                Text("包括最近的请求（方法、路径、状态、耗时、协议、是否复用连接，不含内容和登录凭据）、应用自己的记录和系统收集的崩溃报告。")
            }
            Section {
                LabeledContent("版本", value: AppVersion.display)
                LabeledContent("包名", value: Bundle.main.bundleIdentifier ?? "com.pocketagentdesk.teleply")
            } header: {
                Text("这个版本")
            } footer: {
                Text("新版本由 TestFlight 提醒和安装。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("开发者选项")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.islandReadEnabled() }
        .task {
            #if !DEBUG
            if let result = try? await AppTransaction.shared, case .verified(let transaction) = result {
                verifiedSandbox = transaction.environment == .sandbox
            }
            #endif
        }
    }

    /// 打开本地示例 starts over on the demo: the sheet goes first (this page's own dismiss would only go back).
    private func dismissAll() {
        chrome.settings = false
    }

    /// Why there are no islands: the system's switch, or an iPad that has no Dynamic Island and may have no Live
    /// Activities (the app never starts one when the system says no).
    private var islandUnavailable: String {
        UIDevice.current.userInterfaceIdiom == .pad
            ? "这台 iPad 没有可用的实时活动：iPadOS 支持时到 设置 → 遥应 里打开；不支持时就用不了。"
            : "系统里关了遥应的实时活动：到系统设置 → 遥应 里打开。"
    }

    /// 测一下连接: three status reads of the computer, each timed (web).
    private func probe() {
        probing = true
        Task {
            for index in 1...3 {
                guard speed.enabled else { break }
                let start = ContinuousClock.now
                let result = await model.checkStatus()
                speed.add("连接请求 \(index)/3", elapsed: ContinuousClock.now - start, result: result)
            }
            probing = false
        }
    }
}

/// 最近的请求: 诊断记录 as it stands, newest last.
private struct RecordsView: View {
    var body: some View {
        let lines = DiagnosticsLog.shared.recent
        ScrollView {
            Text(lines.isEmpty ? L("暂无记录") : lines.joined(separator: "\n"))
                .scaledFont(12, design: .monospaced, relativeTo: .caption)
                .foregroundStyle(Palette.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .defaultScrollAnchor(.bottom)
        .background(Palette.page)
        .navigationTitle("最近的请求")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 服务地址 (spec 4.6): the default service needs nothing typed. Another HTTPS service, or back to the default one;
/// only a service that answers is taken, and the app then starts over on it.
private struct ServiceAddressView: View {
    let model: AppModel
    @State private var address: String

    init(model: AppModel) {
        self.model = model
        _address = State(initialValue: model.fixture ? "" : model.origin.header)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("一般不用改：默认连接 Teleply 的服务。自己部署了账号服务时，在这里填它的 HTTPS 根地址。")
                    .bodyFont()
                    .foregroundStyle(Palette.muted)
                TextField("", text: $address, prompt: Text(verbatim: ServiceOrigin.defaultAddress).foregroundStyle(Palette.muted))
                    .bodyFont()
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(connect)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.line, lineWidth: 1))
                    .accessibilityLabel(Text("服务地址"))
                Button("连接这个服务", action: connect)
                    .buttonStyle(PillStyle(kind: .primary))
                    .frame(maxWidth: .infinity)
                    .disabled(model.busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                if model.origin != .default {
                    Button("恢复默认服务") { model.connect(ServiceOrigin.defaultAddress) }
                        .buttonStyle(PillStyle())
                        .frame(maxWidth: .infinity)
                        .disabled(model.busy)
                }
                if let error = model.error {
                    Text(L(error))
                        .noteFont()
                        .foregroundStyle(Palette.danger)
                }
            }
            .padding(20)
        }
        .background(Palette.page)
        .navigationTitle("服务地址")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connect() {
        guard !model.busy, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.connect(address)
    }
}

/// 诊断测速 (web; Android Diagnostics): while it is on, operations that carry a message or a file are timed (from
/// 0.3.0) and 测一下连接 times three status reads. The switch is kept on this phone; the last ten records live in
/// memory only.
@Observable
final class SpeedLog {
    static let shared = SpeedLog()
    private(set) var enabled = UserDefaults.standard.bool(forKey: "teleply.diagnostics.speed")
    private(set) var records: [String] = []
    /// The newest record to show for a moment where the user is (web: a toast), with a serial to tell repeats apart.
    private(set) var shown: (serial: Int, text: String, ok: Bool)?
    @ObservationIgnored private var serial = 0

    func setEnabled(_ on: Bool) {
        enabled = on
        records = []
        UserDefaults.standard.set(on, forKey: "teleply.diagnostics.speed")
    }

    func clear() {
        records = []
    }

    /// "连接请求 1/3：0.412 秒 · 成功", as the web writes it. [notify] ones also show for a moment.
    func add(_ label: String, elapsed: Duration, result: String, notify: Bool = false) {
        guard enabled else { return }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        let text = label + "：" + String(format: "%.3f", seconds) + " 秒 · " + result
        records = Array(([time + " " + text] + records).prefix(10))
        if notify {
            serial += 1
            // 11-27 (design 11-27 §4.4.3): a send's outcome may carry the phone→computer and computer times after it
            // ("请求完成 · 手机→电脑 0.6 秒 · 电脑处理 3.2 秒"), so the first words decide what colour the toast is.
            shown = (serial, text, ["成功", "请求完成"].contains { result.hasPrefix($0) })
        }
    }

    func hide(_ serial: Int) {
        if shown?.serial == serial { shown = nil }
    }
}

/// Each timed operation shown for a moment at the top while 显示操作耗时 is on (web toast; Android DiagnosticToast):
/// dark for a request done, red otherwise.
struct SpeedToast: View {
    @State private var speed = SpeedLog.shared

    var body: some View {
        ZStack {
            if let shown = speed.shown {
                Text(shown.text)
                    .scaledFont(13, relativeTo: .footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(shown.ok ? Color(white: 0.07, opacity: 0.9) : Color(red: 0.73, green: 0.11, blue: 0.11, opacity: 0.9),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 24)
                    .transition(.opacity)
                    .task(id: shown.serial) {
                        AccessibilityNotification.Announcement(shown.text).post()
                        try? await Task.sleep(for: .milliseconds(2_800))
                        speed.hide(shown.serial)
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: speed.shown?.serial)
        .allowsHitTesting(false)
    }
}
