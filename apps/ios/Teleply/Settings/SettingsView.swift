import StoreKit
import SwiftUI
import TeleplyDemo
import TeleplyModel
import TeleplyState
import UIKit

/// 设置 (Android SettingsScreen): standard app hierarchy (Account & Computers → Conversations & Usage →
/// Preferences → Help & About → Sign Out). Developer options stay hidden until unlocked by tapping the
/// version 5 times in 关于遥应 (or in debug / demo / custom-server builds).
struct SettingsView: View {
    @State private var confirmingLogout = false
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var deleting = false
    @State private var deniedCount = 0
    @AppStorage("teleply.developer.unlocked") private var devUnlocked = false

    /// Teleply's privacy policy, on its website (also linked under the web account page).
    static let privacyPolicy = URL(string: "https://pocketagentdesk.com/privacy")!

    private var usageTitle: String {
        let others = model.catalog.agents.contains { !$0.legacy && $0.caps.usage }
        return others ? L("用量") : L("Codex 和 Claude 的用量")
    }

    private var showDeveloper: Bool {
        devUnlocked || LaunchOptions.debugBuild || model.fixture || ServiceSite.of(model.origin) == nil
    }

    private var notifySummary: String {
        switch model.push.phase {
        case .on: return L("已开启")
        case .off, .denied: return L("未开启")
        case .checking, .unavailable: return ""
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let account = model.account {
                    Section {
                        NavigationLink {
                            AccountSettingsView(model: model, deleting: $deleting)
                        } label: {
                            LabeledContent("账号", value: account.email)
                        }
                        Button {
                            dismiss()
                            model.showComputers()
                        } label: {
                            HStack(spacing: 6) {
                                Text("我的电脑")
                                    .foregroundStyle(Palette.ink)
                                Spacer()
                                if let label = model.device?.label, !label.isEmpty {
                                    Text(label)
                                        .foregroundStyle(Palette.muted)
                                        .lineLimit(1)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .listRowBackground(Palette.controlFill)
                }
                if model.device != nil {
                    Section {
                        NavigationLink("已归档对话") { ArchivedView(model: model) }
                        NavigationLink(usageTitle) { UsageView(model: model) }
                        NavigationLink("对话显示") { DisplaySettingsView(model: model) }
                    }
                    .listRowBackground(Palette.controlFill)
                }
                Section {
                    NavigationLink {
                        AppearanceSettingsView(model: model)
                    } label: {
                        LabeledContent("外观", value: L(themeLabel(model.theme)))
                    }
                    if model.device != nil {
                        NavigationLink {
                            NotifySettingsView(model: model)
                        } label: {
                            LabeledContent("通知") {
                                if model.pushWanted && model.push.syncError != nil { Text("异常").foregroundStyle(.red) }
                                else { Text(notifySummary) }
                            }
                        }
                        NavigationLink("语音输入") { VoiceSettingsView(model: model) }
                    }
                    NavigationLink("系统快捷操作") { SystemKeysHelp() }
                    NavigationLink {
                        PermissionSettingsView()
                    } label: {
                        LabeledContent("系统权限", value: deniedCount > 0 ? LF("%lld 项未允许", deniedCount) : "")
                    }
                }
                .listRowBackground(Palette.controlFill)
                Section {
                    if !LaunchOptions.skipsGuidance {
                        NavigationLink("新手指引") { GuideSettings(model: model) }
                    }
                    NavigationLink {
                        AboutSettingsView(model: model, devUnlocked: $devUnlocked)
                    } label: {
                        LabeledContent("关于遥应", value: AppVersion.short)
                    }
                }
                .listRowBackground(Palette.controlFill)
                if showDeveloper {
                    Section {
                        NavigationLink("开发者选项") {
                            DeveloperView(model: model, devUnlocked: $devUnlocked)
                        }
                    }
                    .listRowBackground(Palette.controlFill)
                }
                if model.account != nil && !model.fixture {
                    Section {
                        Button("退出登录", role: .destructive) {
                            confirmingLogout = true
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .listRowBackground(Palette.controlFill)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.page)
            .task(id: model.device?.id) {
                await model.pushRefresh()
                deniedCount = await deniedPermissionCount()
            }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task {
                        await model.pushRefresh()
                        deniedCount = await deniedPermissionCount()
                    }
                }
            }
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
        .alert("退出登录？", isPresented: $confirmingLogout) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) { dismiss(); model.logout() }
        } message: { Text("退出后这台手机将不再收到通知。") }
        .presentationBackground(Palette.page)
        // A new service starts over like a fresh launch (spec 4.6): the sheet makes way for it.
        .onChange(of: model.origin) { dismiss() }
        .onChange(of: model.screen) { if model.screen == .login { dismiss() } }
    }
}

private func themeLabel(_ value: String) -> String {
    switch value {
    case "light": return "浅色"
    case "dark": return "深色"
    default: return "跟随系统"
    }
}

/// 设置 → 账号: email and Delete Account (kept away from Sign Out to prevent accidental taps).
private struct AccountSettingsView: View {
    let model: AppModel
    @Binding var deleting: Bool

    var body: some View {
        List {
            Section {
                if model.fixture { LabeledContent("邮箱", value: model.account?.email ?? "") }
                else {
                    NavigationLink {
                        AccountUpdateView(model: model, changingPassword: false)
                    } label: {
                        LabeledContent("邮箱", value: (model.account?.email ?? "").isEmpty ? L("关联邮箱") : (model.account?.email ?? ""))
                    }
                    NavigationLink("修改密码") { AccountUpdateView(model: model, changingPassword: true) }
                }
            }
            .listRowBackground(Palette.controlFill)
            if !model.fixture {
                Section {
                    Button("删除账号", role: .destructive) { deleting = true }
                }
                .listRowBackground(Palette.controlFill)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("账号管理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 设置 → 对话显示: cross-assistant child conversation grouping switches.
private struct AccountUpdateView: View {
    let model: AppModel
    let changingPassword: Bool
    @State private var old = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var email = ""
    @State private var working = false
    @State private var result: String?

    var body: some View {
        Form {
            SecureField("当前密码", text: $old).textContentType(.password)
            if changingPassword {
                SecureField("新密码", text: $new).textContentType(.newPassword)
                SecureField("确认新密码", text: $confirmation).textContentType(.newPassword)
                if !new.isEmpty && new.count < 12 { Text("新密码至少需要 12 个字符。").foregroundStyle(Palette.danger) }
                else if !confirmation.isEmpty && new != confirmation { Text("两次输入的新密码不一致。").foregroundStyle(Palette.danger) }
            } else {
                TextField("邮箱", text: $email).textContentType(.emailAddress)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button("提交") {
                working = true
                Task {
                    defer { working = false }
                    do {
                        if changingPassword { try await model.changePassword(old: old, password: new) }
                        else {
                            try await model.linkEmail(email: email, old: old)
                            old = ""
                            result = L("验证邮件已发送，请查收邮件")
                        }
                    } catch { result = L(describe(error)) }
                }
            }.disabled(working || old.isEmpty || (changingPassword ? new.count < 12 || new != confirmation : email.isEmpty))
            if let result { Text(result) }
            if changingPassword { Text("修改后，所有已登录的设备都需要用新密码重新登录").foregroundStyle(Palette.muted) }
        }
        .navigationTitle(changingPassword ? L("修改密码") : (model.account?.email.isEmpty == false ? L("更换邮箱") : L("关联邮箱")))
    }
}

private struct DisplaySettingsView: View {
    let model: AppModel

    var body: some View {
        List {
            Section {
                Toggle("将跨助手子对话折叠到主对话下", isOn: Binding(get: { model.groupDelegated }, set: { model.setGroupDelegated($0) }))
                Toggle("自动识别外部工具发起的子对话", isOn: Binding(get: { model.delegationInfer ?? false }, set: { enabled in
                    Task { await model.setDelegationInfer(enabled) }
                }))
                .disabled(model.device == nil || model.delegationInferBusy || model.delegationInfer == nil)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("把同一次任务里其他助手或外部脚本发起的对话归到主对话下，可随时移回顶层。")
                    if let error = model.delegationError {
                        Text(L(error)).foregroundStyle(Palette.danger)
                        Button("重试") { Task { await model.loadDelegationSettings() } }
                    }
                }
            }
            .listRowBackground(Palette.controlFill)
            .tint(.green)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("对话显示")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.device?.id) { await model.loadDelegationSettings() }
    }
}

/// 设置 → 外观: standard checkmark list for system / light / dark.
private struct AppearanceSettingsView: View {
    let model: AppModel
    private static let choices = [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")]

    var body: some View {
        List {
            Section {
                ForEach(Self.choices, id: \.0) { value, label in
                    Button {
                        model.setAppearance(value)
                    } label: {
                        HStack {
                            Text(L(label))
                                .foregroundStyle(Palette.ink)
                            Spacer()
                            if model.theme == value {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Palette.accent)
                            }
                        }
                    }
                    .accessibilityAddTraits(model.theme == value ? [.isSelected] : [])
                }
            }
            .listRowBackground(Palette.controlFill)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("外观")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 设置 → 关于遥应: version (tap 5 times to toggle Developer Options), privacy policy, open-source licences.
private struct AboutSettingsView: View {
    let model: AppModel
    @State private var feedback = false
    private let support = URL(string: "https://pocketagentdesk.com/support")!

    private func copyDiagnostics() {
        let version = model.serverVersion
        let safeVersion = version.range(of: #"^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}(-dev\.[0-9]{1,5})?$"#, options: .regularExpression) != nil ? version : "unknown"
        let category = model.push.syncError != nil ? "push registration" : (model.error == nil ? "none" : "request failed")
        let relay = ServiceSite.of(model.origin).map { " (official " + $0.rawValue + ")" } ?? " (custom)"
        UIPasteboard.general.string = [
            "Teleply " + AppVersion.short, "iOS " + UIDevice.current.systemVersion, UIDevice.current.model,
            "Relay " + safeVersion + relay,
            "Push " + String(describing: model.push.phase), "Error: " + category
        ].joined(separator: "\n")
        feedback = true
    }

    @Binding var devUnlocked: Bool
    @State private var taps = 0
    @State private var hint: String?

    var body: some View {
        List {
            Section {
                Button {
                    let next = taps + 1
                    if next >= 5 {
                        taps = 0
                        devUnlocked.toggle()
                        hint = devUnlocked ? L("已开启开发者选项") : L("已隐藏开发者选项")
                    } else {
                        taps = next
                        if next >= 3 {
                            hint = devUnlocked
                                ? LF("再点 %lld 次隐藏开发者选项", 5 - next)
                                : LF("再点 %lld 次开启开发者选项", 5 - next)
                        } else {
                            hint = nil
                        }
                    }
                } label: {
                    LabeledContent("版本", value: AppVersion.short)
                        .foregroundStyle(Palette.ink)
                }
            } footer: {
                if let hint {
                    Text(hint)
                }
            }
            .listRowBackground(Palette.controlFill)
            Section {
                // Inside the app, not in Safari (App Review).
                Button("使用帮助") { InAppBrowser.open(support) }
                    .foregroundStyle(Palette.ink)
                Button("反馈问题") { copyDiagnostics() }
                    .foregroundStyle(Palette.ink)
                    .confirmationDialog("已复制脱敏诊断信息", isPresented: $feedback, titleVisibility: .visible) {
                        Button("使用帮助") { InAppBrowser.open(support) }
                        Button("邮件联系") { UIApplication.shared.open(URL(string: "mailto:390116927@qq.com")!) }
                    }
                Button("隐私政策") { InAppBrowser.open(SettingsView.privacyPolicy) }
                    .foregroundStyle(Palette.ink)
                NavigationLink("开源组件") { LicencesView() }
            }
            .listRowBackground(Palette.controlFill)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.page)
        .navigationTitle("关于遥应")
        .navigationBarTitleDisplayMode(.inline)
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
private struct LicencesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Markdown 解析用苹果维护的 swift-markdown 0.9.0（Apache-2.0）和 swift-cmark 0.9.0（BSD-2-Clause）。Claude、DeepSeek 图形来自 Simple Icons（CC0），Codex 图形来自 SVG Logos（CC0）；这些标志归各自公司所有。")
                    .bodyFont()
                    .foregroundStyle(Palette.ink)
                Text("数学公式渲染用 SwiftMath 1.8.0（MIT）。")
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

/// 开发者选项: for building and looking into problems, hidden from regular users.
struct DeveloperView: View {
    let model: AppModel
    @Binding var devUnlocked: Bool
    @Environment(Chrome.self) private var chrome
    @Environment(\.dismiss) private var pop
    @State private var speed = SpeedLog.shared
    @State private var verifiedSandbox = false
    @State private var network = DemoHolder.shared.network
    @State private var probing = false
    /// 11-17: the conversation page's probe line (ConversationView), for "reading above is pulled back to the bottom".
    @AppStorage("TeleplyScrollProbe") private var scrollProbe = false
    /// The window shown as if it were narrow (RootView), to check the one-page layout on an iPad.
    @AppStorage("TeleplyForceNarrow") private var forceNarrow = false
    /// The list and the conversation as they were before the phone's own first page (RootView).
    @AppStorage("TeleplyLookOld") private var oldLook = false

    private var canHide: Bool {
        devUnlocked && !LaunchOptions.debugBuild && !model.fixture && ServiceSite.of(model.origin) != nil
    }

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
            }
            .listRowBackground(Palette.controlFill)
            Section("示例") {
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
                        model.relaunch()
                    }
                } else if model.fixture {
                    LabeledContent("本地示例", value: L("使用中"))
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
                            Text("本地示例").foregroundStyle(Palette.ink)
                            Text("固定数据，不连接真实服务").captionFont().foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
            .listRowBackground(Palette.controlFill)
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
                if UIDevice.current.userInterfaceIdiom != .pad {
                    NavigationLink("灵动岛样子") { IslandPreviewPage() }
                }
            } header: {
                Text("灵动岛")
            } footer: {
                Text("岛出现在灵动岛、锁屏和待机显示里；锁屏上看卡片，灵动岛要解锁回桌面看。")
            }
            .listRowBackground(Palette.controlFill)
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
                Toggle("显示滚动诊断", isOn: $scrollProbe)
                Toggle("用旧界面", isOn: $oldLook)
                NavigationLink("最近的请求") { RecordsView() }
                ShareLink(item: DiagnosticsExport(), preview: SharePreview("遥应诊断记录")) {
                    Text("导出诊断记录")
                }
            } header: {
                Text("诊断")
            } footer: {
                Text("诊断记录包括最近的请求耗时和崩溃报告，不含对话内容和登录凭据。")
            }
            .listRowBackground(Palette.controlFill)
            #if DEBUG
            if UIDevice.current.userInterfaceIdiom == .pad {
                Section {
                    Toggle("按窄窗口显示", isOn: $forceNarrow)
                } header: {
                    Text("窗口")
                } footer: {
                    Text("把界面按手机宽度显示，检查窄窗口的列表和推出的对话。只在这个调试版里有。")
                }
                .listRowBackground(Palette.controlFill)
            }
            #endif
            Section {
                LabeledContent("版本", value: AppVersion.display)
                LabeledContent("包名", value: Bundle.main.bundleIdentifier ?? "com.pocketagentdesk.teleply")
            } header: {
                Text("构建信息")
            } footer: {
                Text("新版本由 TestFlight 提醒和安装。")
            }
            .listRowBackground(Palette.controlFill)
            if canHide {
                Section {
                    Button("隐藏开发者选项") {
                        devUnlocked = false
                        pop()
                    }
                    .foregroundStyle(Palette.ink)
                }
                .listRowBackground(Palette.controlFill)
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

/// 服务地址 (spec 4.6): 中国大陆 and 海外 need nothing typed (shared contract 12-07), the one in use checked. Another
/// HTTPS service, and, while one is in use, back to the default one; only a service that answers is taken, and the app
/// then starts over on it.
private struct ServiceAddressView: View {
    let model: AppModel
    @State private var address: String

    init(model: AppModel) {
        self.model = model
        _address = State(initialValue: model.fixture ? "" : model.origin.header)
    }

    /// The site checked: the one in use; none for an address set by hand, or in the local demo.
    private var current: ServiceSite? { model.fixture ? nil : ServiceSite.of(model.origin) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 服务所在地 (shared contract 12-07): the two sites, the one in use checked; a tap moves there as 登录's
                // picker does (AppModel.switchSite). An address typed below checks neither.
                Text("服务所在地")
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(ServiceSite.allCases, id: \.self) { site in
                        Button {
                            model.switchSite(to: site.address)
                        } label: {
                            HStack {
                                Text(LK(site == .cn ? "中国大陆" : "海外"))
                                    .bodyFont()
                                    .foregroundStyle(Palette.ink)
                                Spacer()
                                if current == site {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Palette.accent)
                                }
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .accessibilityAddTraits(current == site ? [.isSelected] : [])
                        if site == .cn {
                            Divider()
                                .padding(.leading, 14)
                        }
                    }
                }
                .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.line, lineWidth: 1))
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
                if ServiceSite.of(model.origin) == nil {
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
