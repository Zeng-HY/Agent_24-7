import SwiftUI
import TeleplyModel
import TeleplyState

/// A project's name in the list: the last part of its folder.
func homeHeading(_ key: String) -> String {
    key.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? L("没放进项目")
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
