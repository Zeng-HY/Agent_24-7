import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * The window at the right of a conversation (Android ReadingDetails.kt): what it is and how it works, the conversations under it,
 * and who waits elsewhere. One line for each, no frames; three signs at the foot.
 */

/// Where the window's two sliders stand on the screen. A drag that begins on one moves its knob, not the window.
@MainActor final class RailPlaces {
    var level = CGRect.null
    var permission = CGRect.null
    func contains(_ point: CGPoint) -> Bool { level.contains(point) || permission.contains(point) }
}

struct ReadingWindow: View, Equatable {
    let model: AppModel
    let rails: RailPlaces
    let close: () -> Void
    /// Closes it too, on the way to another conversation.
    let leave: () -> Void

    @Environment(HomeState.self) private var page: HomeState?
    @Environment(\.slideInsets) private var edges
    @State private var showing: RelatedAsk?
    @State private var renaming = false
    @State private var name = ""
    @State private var scrolled = false

    /// The page beside it is dragged: the window itself is the same all the while.
    nonisolated static func == (one: ReadingWindow, other: ReadingWindow) -> Bool {
        one.model === other.model && one.rails === other.rails
    }

    private var foot: CGFloat { edges.bottom == 0 ? 14 : 5 }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let item = model.shownItem { content(item) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .foregroundStyle(HomeInk.text)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("page.details.open")
        .accessibilityAction(named: Text("返回对话"), close)
        .onAppear { if let item = model.shownItem { model.desk.askChoices(item.key) } }
    }

    @ViewBuilder private func content(_ item: DeskItem) -> some View {
        let rec = model.desk.record(item.key)
        let all = model.row(of: item.key).flatMap { page?.extra[$0.id] } ?? []
        let family = model.family(all: all)
        let others = page.map { $0.directory.others(than: item.key, known: $0.known ?? [:]) } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head(item)
                standing(item, rec)
                about(rec)
                if let family, family.list.total > 0 { under(family) }
                if !others.isEmpty { elsewhere(others) }
            }
            // The knob of the gold bar stands a little beyond the bar's end and must not be cut there.
            .padding(.horizontal, 20)
            .padding(.top, 4)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .contentMargins(.bottom, foot + 77, for: .scrollContent)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 2 } action: { _, now in scrolled = now }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [scrolled ? .clear : .black, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                Color.black
            }
        }
        .sheet(item: $showing) { ask in
            RelatedSheet(model: model, searching: ask == .find) { showing = nil; close() }
        }
        HomeFog(foot: foot)
        VStack(spacing: 6) {
            NoticeToast(text: model.notice) { model.notice = nil }
            actions(item, rec)
        }
    }

    // MARK: What it is

    private func head(_ item: DeskItem) -> some View {
        let title = model.shownTitle
        return HStack(spacing: 12) {
            SourceMark(app: item.app, size: 20).frame(width: 22)
            Text(verbatim: title.isEmpty ? L("对话") : title)
                .scaledFont(18, .semibold, relativeTo: .headline).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            ConversationMenu(model: model, leave: close).padding(.trailing, -11)
        }
        .frame(minHeight: 44)
    }

    private func standing(_ item: DeskItem, _ rec: DeskRecord?) -> some View {
        let chat = model.chat
        let mark = StateMark(chat?.status ?? "", rec, down: model.desk.down)
        let from: Int64 = [rec?.started ?? 0, item.created, chat?.created ?? 0].first { $0 > 0 } ?? 0
        let to: Int64 = rec.map { $0.active ? 0 : $0.ended > 0 ? $0.ended : item.at } ?? chat?.updated ?? 0
        let time = DeskWords.stretch(from, to, now: model.desk.clock)
        return HStack(spacing: 12) {
            StateSign(mark: mark, part: rec?.part).frame(width: 22)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { place(item); clock(time) }
                VStack(alignment: .leading, spacing: 2) { place(item); clock(time) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scaledFont(14, relativeTo: .subheadline)
        .foregroundStyle(HomeInk.dim)
        .frame(minHeight: 28)
        .padding(.bottom, 8)
    }

    /// The main one of its thread, or the way back to what it stands under.
    @ViewBuilder private func place(_ item: DeskItem) -> some View {
        if let above = model.openedUnder {
            let title = above.title.isEmpty ? L("返回主对话") : above.title
            Button { leave(); model.openParent() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                    Text(verbatim: title).lineLimit(1)
                }
                .padding(.vertical, 14).contentShape(Rectangle()).padding(.vertical, -14)
            }
            // A long name gives way to the time beside it.
            .frame(idealWidth: 64, alignment: .leading)
            .accessibilityLabel(Text(verbatim: above.title.isEmpty ? title : LF("返回主对话 · %@", title)))
            .accessibilityIdentifier("page.parent")
        } else if item.kind.isEmpty && model.chat?.kind.isEmpty != false {
            Text(verbatim: Labels.pick("主对话", english: "Main conversation")).fixedSize()
        }
    }

    @ViewBuilder private func clock(_ time: String) -> some View {
        if !time.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "clock").font(.system(size: 14)).accessibilityHidden(true)
                Text(verbatim: time).monospacedDigit()
            }
            .fixedSize()
        }
    }

    @ViewBuilder private func about(_ rec: DeskRecord?) -> some View {
        let folder = [rec?.folder, model.chat?.folder, rec?.cwd].compactMap { $0 }.first { !$0.isEmpty }
        if let folder {
            WindowLine("folder") {
                Text(verbatim: folder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .accessibilityLabel(Text(verbatim: Labels.pick("文件夹：", english: "Folder: ") + folder))
            }
        }
        if let rec {
            DetailControls(model: model, rec: rec, owner: model.desk.bindingID, rails: rails).id(rec.key)
        }
        Button { model.workspace.panel("files") } label: {
            WindowLine("doc") {
                Text("对话文件")
                Spacer(minLength: 0)
                if let count = rec?.madeCount, count > 0 { Text(verbatim: String(count)).monospacedDigit() }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(HomeInk.dim)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("page.files")
        if let old = rec?.previousNames, !old.isEmpty {
            WindowLine("tag") {
                Text(verbatim: old.joined(separator: "，")).scaledFont(15).foregroundStyle(HomeInk.dim).textSelection(.enabled)
            }
        }
    }

    // MARK: Other conversations

    @ViewBuilder private func under(_ family: OpenFamily) -> some View {
        let list = family.list
        let first = list.first(down: model.desk.down) { model.desk.record($0) }
        HStack(spacing: 0) {
            Button { showing = .all } label: {
                WindowLine("arrow.triangle.branch") {
                    Text(verbatim: relatedTitle).fontWeight(.semibold)
                    Text(verbatim: String(list.total)).monospacedDigit().foregroundStyle(HomeInk.dim).padding(.leading, -4)
                }
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("page.children")
            if list.total > 4 {
                Button { showing = .find } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .padding(.trailing, -11)
                .accessibilityLabel(Text("搜索"))
                .accessibilityIdentifier("page.children.find")
            }
        }
        .padding(.top, 20)
        ForEach(first) { entry in
            let rec = model.desk.record(entry.id)
            WindowConversation(assistant: model.catalog.name(entry.app), app: entry.app, name: entry.name(rec),
                               mark: entry.mark(rec, down: model.desk.down), part: rec?.part) {
                leave()
                model.open(entry, of: family)
            }
            .accessibilityIdentifier("page.child." + entry.id)
        }
        if list.total > first.count {
            Button { showing = .all } label: {
                HStack(spacing: 6) {
                    Text(verbatim: Labels.pick("查看全部", english: "Show all")).scaledFont(15)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
                }
                .foregroundStyle(HomeInk.dim)
                .padding(.leading, 34)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("page.children.all")
        }
    }

    @ViewBuilder private func elsewhere(_ others: [HomeTopic]) -> some View {
        Text(verbatim: Labels.pick("其他对话", english: "Other conversations"))
            .scaledFont(17, .semibold)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 20)
        ForEach(others) { topic in
            WindowConversation(assistant: model.catalog.name(topic.item.app), app: topic.item.app, name: topic.title,
                               mark: topic.mark ?? .unread, part: topic.record?.part) {
                leave()
                model.open(topic.item)
            }
            .accessibilityIdentifier("page.other." + topic.id)
        }
    }

    // MARK: What can be done with it

    private func actions(_ item: DeskItem, _ rec: DeskRecord?) -> some View {
        let owner = model.desk.bindingID
        let row = model.ownRow(of: item.key).flatMap { $0.id == "thread:" + item.key ? $0 : nil }
        return HStack(spacing: 12) {
            if let row {
                Button { model.deskAction(owner) { await $0.pin(row.id, !row.pinned) } } label: {
                    sign(row.pinned ? "pin.fill" : "pin").foregroundStyle(row.pinned ? Look.pair(0xB98411, 0xE7BF43) : HomeInk.text)
                }
                .accessibilityLabel(Text(L(row.pinned ? "取消置顶" : "置顶")))
                .accessibilityIdentifier("page.pin")
            }
            if model.shownNameID != nil {
                Button { name = model.shownTitle; renaming = true } label: { sign("pencil") }
                    .accessibilityLabel(Text("改名"))
                    .accessibilityIdentifier("page.rename")
            }
            Spacer(minLength: 0)
            if model.chat?.kind.isEmpty != false && item.kind.isEmpty && model.catalog.can(item.app, { $0.archive }) {
                Button {
                    guard model.screen == .reading else { return }
                    model.archive(model.chat(of: item))
                    // Its line on the first page says so and can bring it back.
                    if model.hidden.contains(item.key) { model.back() }
                } label: { sign("archivebox") }
                .disabled(rec?.active == true || model.desk.down || model.chat?.status == "running" && rec == nil)
                .accessibilityLabel(Text("归档"))
                .accessibilityIdentifier("page.archive")
            }
        }
        .padding(.horizontal, 11)
        .padding(.bottom, foot + 2)
        .alert("改名", isPresented: $renaming) {
            TextField("对话名称", text: $name).accessibilityIdentifier("page.rename.name")
            Button("取消", role: .cancel) {}
            Button("完成") {
                guard let id = model.shownNameID, model.shownItem?.key == item.key else { return }
                guard let text = renameTitle(name) else { model.notice = "名字要 1 到 80 个字"; return }
                model.deskAction(owner) { await $0.name(id, text) }
            }
            .disabled(renameTitle(name) == nil)
        }
    }

    private func sign(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 20, weight: .medium))
            .frame(width: 46, height: 46).contentShape(Rectangle())
    }
}

var relatedTitle: String { Labels.pick("子任务与相关对话", english: "Subtasks and related") }

struct WindowSign: View {
    let symbol: String
    var body: some View { Image(systemName: symbol).font(.system(size: 18, weight: .medium)) }
}

/// One line of the window: its sign in a column of 22, then what it says.
struct WindowLine<Sign: View, Words: View>: View {
    let sign: Sign
    let words: Words

    init(@ViewBuilder sign: () -> Sign, @ViewBuilder words: () -> Words) {
        self.sign = sign()
        self.words = words()
    }

    var body: some View {
        HStack(spacing: 12) {
            sign.frame(width: 22).accessibilityHidden(true)
            words
        }
        .scaledFont(17)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

extension WindowLine where Sign == WindowSign {
    init(_ symbol: String, @ViewBuilder words: () -> Words) { self.init(sign: { WindowSign(symbol: symbol) }, words: words) }
}

/// A conversation the window leads to: whose it is, its name, and one sign for how it stands.
private struct WindowConversation: View {
    let assistant: String
    let app: String
    let name: String
    let mark: StateMark
    let part: Double?
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SourceMark(app: app, size: 17).frame(width: 22)
                Text(verbatim: name).scaledFont(16).lineLimit(size.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                StateSign(mark: mark, part: part)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: [assistant, name, mark.words].joined(separator: ", ")))
    }
}
