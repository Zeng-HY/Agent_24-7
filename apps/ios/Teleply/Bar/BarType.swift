import SwiftUI
import TeleplyModel
import TeleplyState

/// Search-only input never borrows the draft, the recipient or the keyboard shortcut of a new conversation.
struct TypeBox: View {
    let model: AppModel
    @Binding var text: String
    @Binding var aim: SayTarget?
    let find: Bool
    let send: (SayTarget, String) -> Bool
    var rest: () -> Void = {}
    var back: (() -> Void)?
    var close: (() -> Void)?
    var rowStart: ((CGFloat) -> Void)?
    @FocusState private var focused: Bool

    private var target: SayTarget? { find ? nil : aim ?? model.freshTarget() }

    var body: some View {
        BlackBar {
            if find || target?.item == nil {
                BarFind(model: model, text: text, searchOnly: find, clear: finish)
            }
            if !find {
                recipients.padding(.horizontal, 10).padding(.top, 10)
            }
        } row: {
            if let rowStart {
                field.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("black.bar")).minY } action: { rowStart($0) }
            } else {
                field
            }
        }
        .onAppear { focused = true }
        .onChange(of: focused) { _, active in
            if !active { rest() }
        }
    }

    @ViewBuilder private var recipients: some View {
        if let target, let item = target.item {
            HStack(spacing: 4) {
                if close != nil {
                    Menu {
                        ForEach([item.app] + model.others(than: item), id: \.self) { app in
                            Button { aim = target.given(to: app) } label: {
                                Text(verbatim: Labels.sourceName(app, catalog: model.catalog))
                            }
                        }
                        if let fresh = model.freshTarget() {
                            Button("新的一件") { aim = fresh }
                        }
                    } label: { recipient(target, item) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                } else {
                    recipient(target, item)
                }
                dismiss
            }
        } else if case let .fresh(app, folder, projectless) = target {
            HStack(spacing: 0) {
                FreshPicker(model: model, app: app, folder: folder, aim: $aim) {
                    model.startNew(app: app, folder: folder, projectless: projectless, text: text)
                    finish()
                }
                if close != nil { dismiss }
            }
        } else if close != nil {
            dismiss
        }
    }

    private func recipient(_ target: SayTarget, _ item: DeskItem) -> some View {
        let name: String
        if case .hand = target { name = Labels.sourceName(target.app, catalog: model.catalog) }
        else { name = item.title }
        return HStack(spacing: 8) {
            SourceMark(app: target.app, size: 23, color: Look.markOnBlack(target.app))
            Text(verbatim: LF("给 %@", name)).scaledFont(16).lineLimit(2)
        }
        .foregroundStyle(Look.onBlack)
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var dismiss: some View {
        Button {
            if let close { close() } else { aim = nil }
        } label: {
            Image(systemName: "xmark").scaledFont(16).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(close == nil ? Text("新的一件") : Text("不发"))
    }

    private var field: some View {
        let hint = find ? L("找哪件") : (target?.item == nil ? L("做件新的，或者找以前的") : L("按住，接着说"))
        return HStack(alignment: .bottom, spacing: 0) {
            if find, let back {
                Button(action: back) {
                    Image(systemName: "list.bullet").scaledFont(19).frame(width: 54, height: 56).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("回去"))
                .accessibilityIdentifier("home.all")
            }
            TextField("", text: $text, prompt: Text(verbatim: hint).foregroundStyle(Look.onBlackDim), axis: .vertical)
                .textFieldStyle(.plain)
                .scaledFont(17)
                .lineLimit(1...5)
                .tint(Look.markOnBlack("antigravity"))
                .focused($focused)
                .padding(.vertical, 8)
                .frame(minHeight: Look.barRow)
                .padding(.leading, find ? 0 : 18)
                .accessibilityLabel(Text(verbatim: hint))
                .accessibilityIdentifier("home.field")
            if find {
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark").scaledFont(16).frame(width: 54, height: 56).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("清空"))
                }
            } else if let target, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if case let .fresh(app, folder, projectless) = target {
                    Button {
                        guard model.freshApps.contains(app), !model.workspace.busy else { return }
                        model.startNew(app: app, folder: folder, projectless: projectless, text: text)
                        model.workspace.reviewPlan()
                        finish()
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Text("先策划").scaledFont(15, .medium).fixedSize()
                            Image(systemName: "list.number")
                        }
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(model.workspace.busy)
                    .accessibilityLabel(Text("先策划"))
                    .accessibilityIdentifier("home.plan")
                }
                sendButton(target)
            }
        }
        .padding(.trailing, text.isEmpty ? 16 : 0)
    }

    private func sendButton(_ target: SayTarget) -> some View {
        let enabled = !find && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            guard !find, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard send(target, text) else { return }
            // The sender consumed this draft. An earlier draft may already be visible underneath it.
            if !find { aim = nil }
            focused = false
            rest()
            close?()
        } label: {
            Image(systemName: "arrow.up")
                .scaledFont(19, .semibold)
                .foregroundStyle(enabled ? Gilt.gold : Palette.muted)
                .frame(width: 38, height: 38)
                .background(enabled ? Color.black : Palette.controlFill, in: Circle())
                .frame(width: 54, height: 56)
                .contentShape(Rectangle())
        }
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityLabel(Text("发送"))
        .accessibilityIdentifier("home.send")
        .disabled(!enabled)
    }

    private func finish() {
        text = ""
        if !find { aim = nil }
        focused = false
        rest()
        close?()
    }
}

private struct FreshPicker: View {
    let model: AppModel
    let app: String
    let folder: String
    @Binding var aim: SayTarget?
    let more: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                apps
                folderMenu
            }
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) { apps }
                    VStack(alignment: .leading, spacing: 2) {
                        appButton(app)
                        let rest = model.freshApps.filter { $0 != app }
                        ForEach(Array(stride(from: 0, to: rest.count, by: 4)), id: \.self) { start in
                            HStack(spacing: 2) {
                                ForEach(rest.dropFirst(start).prefix(4), id: \.self) { appButton($0) }
                            }
                        }
                    }
                }
                folderMenu
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var apps: some View {
        ForEach(model.freshApps, id: \.self) { appButton($0) }
    }

    private func appButton(_ candidate: String) -> some View {
        let selected = candidate == app
        let name = Labels.sourceName(candidate, catalog: model.catalog)
        return Button {
            if !selected { aim = model.freshTarget(app: candidate) }
        } label: {
            HStack(spacing: 8) {
                SourceMark(app: candidate, size: 23, color: Look.markOnBlack(candidate))
                if selected { Text(verbatim: name).scaledFont(15, .semibold) }
            }
            .padding(.horizontal, selected ? 12 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .background(Look.button.opacity(selected ? 1 : 0), in: Capsule())
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var folderMenu: some View {
        let folders = model.freshFolders(app)
        let selected = folders.first { $0.path == folder }?.name ?? ""
        let leaf = folder.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        let projectless = model.catalog.caps(app).newProjectless
        let title = folder.isEmpty ? (projectless ? L("无项目") : L("选项目")) : (selected.isEmpty ? (leaf ?? folder) : selected)
        return Menu {
            ForEach(Array(folders.enumerated()), id: \.offset) { _, entry in
                Button {
                    aim = .fresh(app: app, folder: entry.path, projectless: false)
                } label: {
                    Text(verbatim: entry.name.isEmpty ? entry.path : entry.name)
                    if entry.path == folder { Image(systemName: "checkmark") }
                }
            }
            if projectless {
                Button("无项目") { aim = .fresh(app: app, folder: "", projectless: true) }
            }
            Button("更多…", action: more)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            }
            .scaledFont(15)
            .foregroundStyle(Look.onBlackDim)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        .accessibilityIdentifier("home.folder")
    }
}
