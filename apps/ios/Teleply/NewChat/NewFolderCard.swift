import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * Where a new conversation will work (Android NewFolders.kt): one row with the chosen folder's name, and a card that grows out
 * of that row with all of them. Which folder is meant and whether it is missing is worked out in WorkspaceModel+Folders.
 */

/// What the card shows: the question about a folder that is not there, the folders, the ones found, or the line that names a new one.
enum FolderPage { case ask, list, find, name }

/// The folder card of one panel.
@Observable
final class FolderPick {
    /// Nil: shut, or on its way back into the row.
    private(set) var page: FolderPage?
    /// The card is drawn: from the tap on the row until it is back in it. Nothing under it can be reached meanwhile.
    private(set) var shown = false
    /// What it showed before it was shut, for the way back.
    private(set) var last = FolderPage.list
    /// Where the row stands on the screen.
    var row = CGRect.zero
    /// The words of the first message had the keyboard and get it back.
    @ObservationIgnored var returns = false

    func open(_ at: FolderPage) {
        last = at
        page = at
        shown = true
    }

    func shut() { page = nil }
    func gone() { if page == nil { shown = false } }

    /// At once, without the way back: the draft belongs to another assistant now.
    func drop() {
        page = nil
        shown = false
        returns = false
    }
}

/// The panel's list of folders, worked out again only when something it is made of has changed. Its order is read once per
/// assistant: a conversation that moves must not shuffle the list under the finger.
final class FolderMemo {
    private var turns: (app: String, places: [String])?
    private var made: (rows: [JSONValue], chosen: String, list: [NewFolder])?

    /// [order]: the folders this assistant used, the last one first.
    func list(_ rows: [JSONValue], app: String, chosen: String, order: () -> [String]) -> [NewFolder] {
        if turns?.app != app {
            turns = (app, order())
            made = nil
        }
        if let made, made.chosen == chosen, made.rows == rows { return made.list }
        let list = newFolders(rows, recent: turns?.places ?? [], chosen: chosen)
        made = (rows, chosen, list)
        return list
    }
}

/// The panel's folder line for the draft in [workspace]. Without a folder it begins in the one used last. [ready]: the draft is there.
struct NewFolderPlace: View {
    let workspace: WorkspaceModel
    let folders: [NewFolder]
    let ready: Bool
    let pick: FolderPick
    let open: () -> Void

    var body: some View {
        let name = ready ? workspace.folderName(folders) : nil
        let hint = ready && workspace.folderHint(folders)
        let saved = workspace.saved
        NewFolderRow(name: name ?? (hint ? L("选择工作区") : ""), fresh: ready && !workspace.folderMaking.isEmpty, hint: hint,
                     missing: ready && workspace.wish?.missing == true, pick: pick, open: open)
            .task(id: [workspace.key?.app ?? "", saved["folder"].string(), saved["new_folder"].string(), folders.first?.path ?? "",
                       "\(ready) \(workspace.wish == nil) \(workspace.newFoldersCurrent)"]) {
                if ready { workspace.takeFirstFolder(folders) }
            }
    }
}

/// The chosen folder's name and nothing else; all of it opens the card. A golden dot: it has to be asked about.
private struct NewFolderRow: View {
    let name: String
    /// A new one, made when the first message goes out.
    let fresh: Bool
    /// Nothing is chosen yet, and something has to be.
    let hint: Bool
    let missing: Bool
    let pick: FolderPick
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: fresh ? "folder.badge.plus" : "folder")
                    .foregroundStyle(.secondary).frame(width: 21)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                Text(verbatim: name)
                    .foregroundStyle(hint ? Color.secondary : Color.primary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Over the middle of the gold bar's knob at its highest stop.
                if missing { StateSign(mark: .waiting).frame(width: 36) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { pick.row = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: Labels.pick("项目文件夹", english: "Project folder")))
        .accessibilityValue(Text(verbatim: missing ? name + Labels.pick("，电脑上没有", english: ", not on this computer") : name))
        .accessibilityIdentifier("new.project")
        .accessibilityAction { open() }
    }
}

/// The card on its way out of the row: only the line that stands for the row shows at first, then the rest opens round it.
nonisolated private struct FolderOutline: Shape {
    var shape: CGFloat
    let line: CGFloat
    let tall: CGFloat

    var animatableData: CGFloat {
        get { shape }
        set { shape = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let rest = 1 - shape
        let part = min(tall, rect.height)
        let from = min(max(0, line), rect.height - part)
        let top = from * rest
        let bottom = rect.height - (rect.height - from - part) * rest
        let box = CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(0, bottom - top))
        return Path(roundedRect: box, cornerRadius: min(24 + 10 * shape, box.height / 2), style: .continuous)
    }
}

/// How far the list is scrolled. Read only when the card starts to move, so nothing is drawn again while it scrolls.
private final class FolderScroll {
    var offset: CGFloat = 0
}

/// Nothing but the finger's own feedback: a line darkens a little, the veil not at all.
private struct FolderPress: ButtonStyle {
    var shade = 0.06

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(Color.primary.opacity(configuration.isPressed ? shade : 0))
    }
}

/// The card itself, over the whole panel.
struct NewFolderCard: View {
    let workspace: WorkspaceModel
    let pick: FolderPick
    let folders: [NewFolder]
    /// Above it the assistants and the first line of the message stay in sight.
    var top: CGFloat = 116
    /// Gives the words of the first message the keyboard back.
    let write: () -> Void

    private enum Field { case find, name }
    private enum Answer { case make, plain }

    private static let edge: CGFloat = 6
    /// Above and below the lines, and between the list and what stands under it.
    private static let air: CGFloat = 8
    private static let gap: CGFloat = 4

    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelKeyboard) private var keyboard
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 44
    @FocusState private var field: Field?
    @State private var words = ""
    @State private var name = ""
    @State private var asked = ""
    @State private var answer: Answer?
    /// Why no folder can be made; stands in the line for a moment.
    @State private var said = false
    @State private var question: CGFloat = 44
    @State private var scroll = FolderScroll()

    @State private var frame = CGRect.zero
    @State private var spot: (line: CGFloat, tall: CGFloat) = (8, 44)
    @State private var played = false
    @State private var shape: CGFloat = 0
    @State private var move: CGFloat = 0
    @State private var opacity = 0.0
    @State private var veil = 0.0

    private var app: String { workspace.key?.app ?? "" }
    private var options: NewChatOptions { workspace.newOptions }
    private var page: FolderPage { pick.page ?? pick.last }
    private var open: Bool { pick.page != nil }
    private var fill: Color { Look.pair(0xFFFFFF, 0x2E2D2A) }

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .bottom) {
                Button { if open { pick.shut() } } label: {
                    Color.black.opacity(scheme == .dark ? 0.27 : 0.12).opacity(veil).contentShape(Rectangle())
                }
                .buttonStyle(FolderPress(shade: 0))
                // With the keyboard the paper is as wide as the screen, eight more on each side than what stands on it (GrownPanel).
                .padding(.horizontal, -8)
                .ignoresSafeArea()
                .accessibilityLabel(Text("收起"))
                .accessibilityIdentifier("folder.veil")
                // One paper for all of its pages: it takes the height of the next one while the words of that come in. Without a stack round
                // them each page has a paper of its own, and the one before goes away with it (12-30).
                ZStack(alignment: .bottomLeading) { card(space.size.height - keyboard - top - Self.edge) }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(fill)
                    .clipShape(FolderOutline(shape: shape, line: spot.line, tall: spot.tall))
                    .offset(y: (pick.row.midY - frame.minY - spot.line - spot.tall / 2) * (1 - move))
                    .opacity(opacity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                    .allowsHitTesting(open)
                    .padding(Self.edge)
                    .padding(.bottom, keyboard)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("folder.card")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .foregroundStyle(HomeInk.text)
        .font(.body)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, back)
        // Where the card stands has to be drawn once before it can come out of the row.
        .onChange(of: frame.height > 0) { if frame.height > 0 { begin() } }
        .task {
            if workspace.catalog.isLegacy(app) { workspace.loadNewFolders() }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            begin()
        }
        .onChange(of: open) { if played { play(open) } }
        .onChange(of: workspace.wish?.name, initial: true) { _, wanted in
            if let wanted { asked = wanted }
            // It has turned up on the computer after all, or was just answered.
            else if pick.page == .ask { pick.shut() }
        }
        .onChange(of: field) { if field == .find, pick.page == .list { pick.open(.find) } }
        .task(id: said) {
            guard said else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            said = false
        }
    }

    // MARK: Out of the row and back

    private func begin() {
        guard !played else { return }
        played = true
        spot = place()
        Task { @MainActor in
            // One frame with the line in its place, still unseen: the way out starts from there.
            try? await Task.sleep(for: .milliseconds(16))
            play(open)
        }
    }

    private func play(_ opening: Bool) {
        let end: CGFloat = opening ? 1 : 0
        let typed = page == .name || page == .find
        // The keyboard that is up goes over to the message instead of down and up again.
        if !opening { if typed, pick.returns { write() } else { field = nil } }
        func finished() {
            guard !opening, pick.page == nil else { return }
            pick.gone()
            if !typed, pick.returns { write() }
        }
        guard !still else {
            (shape, move, opacity, veil) = (end, end, Double(end), Double(end))
            finished()
            return
        }
        spot = place()
        withAnimation(.linear(duration: 0.3), completionCriteria: .logicallyComplete) { veil = Double(end) } completion: { finished() }
        if opening || !typed {
            withAnimation(.goldEase(opening ? 0.36 : 0.3)) { shape = end }
            withAnimation(.goldEase(opening ? 0.42 : 0.3)) { move = end }
        }
        let fade: Animation = opening ? .linear(duration: 0.08) : typed ? .linear(duration: 0.12) : .linear(duration: 0.1).delay(0.2)
        withAnimation(fade) { opacity = Double(end) }
    }

    /// The line that stands for the row: the chosen folder's, or the answer to the question.
    private func place() -> (line: CGFloat, tall: CGFloat) {
        let options = options
        let foot = frame.height - Self.air
        if page == .ask, !ownFolders(app) {
            switch answer {
            case .make: return (Self.air + question, line)
            case .plain: return (Self.air + question + (mayMake(options) ? line : 0), line)
            case nil: return (Self.air, question)
            }
        }
        let made = options.offers("create_folder") || options.folderSilent
        let saved = workspace.saved
        let folder = folderPlace(saved["folder"].string())
        if workspace.wish == nil {
            if !saved["new_folder"].string().isEmpty, made { return (foot - line, line) }
            if folder.isEmpty, saved["projectless"].bool(), options.offersDefault { return (foot - line - (made ? line : 0), line) }
        }
        let top = Self.air + (folders.count > 6 ? line : 0) + (page == .ask ? Self.air + question : 0)
        let low = foot - Self.gap - line * CGFloat((made ? 1 : 0) + (options.offersDefault ? 1 : 0))
        if let index = folders.find(words).firstIndex(where: { $0.id == folder }) {
            let y = top + CGFloat(index) * line - scroll.offset
            if y > top - line / 2, y < low - line / 2 { return (y, line) }
        }
        return (top, line)
    }

    /// One step back: from the found ones and the name to the list, from the list to the question that brought it.
    private func back() {
        switch pick.page {
        case .find, .name:
            field = nil
            words = ""
            turn(.list)
        case .list: if workspace.wish?.missing == true { turn(.ask) } else { pick.shut() }
        case .ask: pick.shut()
        case nil: break
        }
    }

    private func turn(_ to: FolderPage) {
        withAnimation(still ? nil : .goldEase(0.24)) { pick.open(to) }
    }

    // MARK: What it shows

    @ViewBuilder private func card(_ room: CGFloat) -> some View {
        Group {
            switch page {
            case .name: naming
            case .ask: asking(room)
            case .list, .find: choices(room, chosen: workspace.wish == nil)
            }
        }
        // What stands in a line moves as one: the marks used to trail behind their words.
        .geometryGroup()
        .transition(.asymmetric(insertion: .opacity.animation(still ? nil : .linear(duration: 0.12)), removal: .identity))
    }

    /// A new folder can be made here, as far as is known: the line stands, and a tap says why where it cannot.
    private func mayMake(_ options: NewChatOptions) -> Bool {
        options.offers("create_folder") || ["codex", "claude"].contains(app)
    }

    private func asking(_ room: CGFloat) -> some View {
        let wanted = workspace.wish?.name ?? asked
        let own = ownFolders(app)
        let host = workspace.catalog.name(app)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                StateSign(mark: .waiting).frame(width: 21).accessibilityHidden(true)
                Text(verbatim: own ? Labels.pick("\(host) 里没有「\(wanted)」", english: "“\(wanted)” is not in \(host)")
                                   : Labels.pick("电脑上没有「\(wanted)」文件夹", english: "No “\(wanted)” folder on this computer"))
                    .fontWeight(.semibold)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, 14).padding(.trailing, 18)
            .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { question = $0 }
            .padding(.top, Self.air)
            .accessibilityIdentifier("folder.ask")
            if own {
                choices(room - question - Self.air, chosen: false)
            } else {
                let options = options
                if mayMake(options) {
                    makeLine(Labels.pick("新建「\(wanted)」", english: "Create “\(wanted)”"), chosen: false, options) {
                        guard NewChatOptions.folderIssue(wanted) == nil else {
                            name = wanted
                            return turn(.name)
                        }
                        answer = .make
                        workspace.chooseNewFolder(wanted)
                        pick.shut()
                    }
                }
                if options.offersDefault {
                    FolderLine(label: Labels.pick("默认文件夹", english: "Default folder"), symbol: "house", height: line) {
                        guard open else { return }
                        answer = .plain
                        workspace.pickFolder("")
                        pick.shut()
                    }
                    .accessibilityIdentifier("folder.default")
                }
                FolderLine(label: Labels.pick("选别的文件夹", english: "Choose another folder"), symbol: "folder", height: line) {
                    if open { turn(.list) }
                }
                .accessibilityIdentifier("folder.others")
                Color.clear.frame(height: Self.air)
            }
        }
    }

    /// The line that makes a folder. Where the computer cannot, the line stays, and a tap says why nothing happens.
    private func makeLine(_ label: String, chosen: Bool, _ options: NewChatOptions, act: @escaping () -> Void) -> some View {
        let can = options.offers("create_folder")
        return FolderLine(label: can || !said ? label : whyNot, symbol: "folder.badge.plus", chosen: chosen, faint: !can, height: line) {
            guard open else { return }
            if can { act() } else { said = true }
        }
        .accessibilityIdentifier("new.folder")
    }

    private var whyNot: String {
        workspace.newOptionsCurrent ? Labels.pick("电脑端更新以后才能新建", english: "Update Teleply on the computer first")
            : Labels.pick("还没连上电脑", english: "The computer has not answered yet")
    }

    /// [chosen]: the draft's folder is the one that counts; false while another one is asked for.
    @ViewBuilder private func choices(_ room: CGFloat, chosen: Bool) -> some View {
        let options = options
        let saved = workspace.saved
        let place = chosen ? folderPlace(saved["folder"].string()) : ""
        let creating = saved["new_folder"].string()
        let search = folders.count > 6
        let make = options.offers("create_folder") || options.folderSilent
        let made = chosen && make && !creating.isEmpty
        let found = folders.find(words)
        let buttons = CGFloat((search ? 1 : 0) + (options.offersDefault ? 1 : 0) + (make ? 1 : 0))
        let height = min(line * CGFloat(folders.count), line * 6.6, max(line * 2.2, room - 2 * Self.air - Self.gap - line * buttons))
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.air)
            if search {
                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass").foregroundStyle(HomeInk.dim).frame(width: 21)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    TextField("", text: $words, prompt: Text(verbatim: Labels.pick("找文件夹", english: "Find a folder")))
                        .focused($field, equals: .find)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.done).tint(Gilt.gold)
                        .accessibilityLabel(Text(verbatim: Labels.pick("找文件夹", english: "Find a folder")))
                        .accessibilityIdentifier("folder.find")
                }
                .padding(.leading, 14).padding(.trailing, 18)
                .frame(height: line)
                .contentShape(Rectangle())
                .onTapGesture { field = .find }
            }
            if !folders.isEmpty {
                ZStack(alignment: .topLeading) {
                    FolderRows(rows: found, words: words, chosen: place, line: line, height: height, fill: fill, scroll: scroll) { folder in
                        guard open else { return }
                        workspace.pickFolder(folder.path)
                        pick.shut()
                    }
                    if found.isEmpty { note(Labels.pick("没有这个文件夹", english: "No such folder")) }
                }
                .frame(height: height)
            } else if !workspace.newData["folders"].isObject {
                if workspace.newFoldersReading {
                    note(Labels.pick("正在读取…", english: "Loading…"))
                } else {
                    Button { workspace.loadNewFolders() } label: { note(Labels.pick("没读到，点一下重试", english: "Could not load. Tap to retry")) }
                        .buttonStyle(FolderPress())
                }
            } else if !options.offersDefault {
                note(app == "deepseek" ? Labels.pick("电脑上的 DeepSeek 还没有工作区", english: "No workspace in DeepSeek on the computer yet")
                                       : Labels.pick("电脑上还没有项目文件夹", english: "No project folder on the computer yet"))
            }
            Color.clear.frame(height: Self.gap)
            if options.offersDefault {
                let plain = chosen && saved["projectless"].bool() && place.isEmpty && creating.isEmpty
                FolderLine(label: Labels.pick("默认文件夹", english: "Default folder"), symbol: "house", chosen: plain, height: line) {
                    guard open else { return }
                    workspace.pickFolder("")
                    pick.shut()
                }
                .accessibilityIdentifier("folder.default")
            }
            if make {
                makeLine(made ? creating : Labels.pick("新建文件夹", english: "New folder"), chosen: made, options) {
                    // A name that was looked for and is not there is the one to make.
                    name = workspace.wish?.name ?? (made ? creating : found.isEmpty ? words.trimmingCharacters(in: .whitespacesAndNewlines) : "")
                    turn(.name)
                }
            }
            Color.clear.frame(height: Self.air)
        }
    }

    private func note(_ words: String) -> some View {
        Text(verbatim: words).foregroundStyle(HomeInk.dim).lineLimit(1).minimumScaleFactor(0.8)
            .padding(.leading, 49).padding(.trailing, 18)
            .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// Only the name: the folder is made when the first message goes out.
    private var naming: some View {
        let made = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let can = options.offers("create_folder")
        let issue = can ? NewChatOptions.folderIssue(made) : whyNot
        let good = issue == nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "folder.badge.plus").foregroundStyle(HomeInk.dim).frame(width: 21)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                TextField("", text: $name, prompt: Text(verbatim: Labels.pick("文件夹名字", english: "Folder name")))
                    .focused($field, equals: .name)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.done).tint(Gilt.gold)
                    .onSubmit(accept)
                    .accessibilityLabel(Text(verbatim: Labels.pick("文件夹名字", english: "Folder name")))
                    .accessibilityIdentifier("new.folder.name")
                Button(action: accept) {
                    Image(systemName: "checkmark").font(.system(size: 17, weight: .medium))
                        .foregroundStyle(good ? Gilt.gold : Look.pair(0x777777, 0xB8B8B8))
                        .frame(width: 40, height: 40)
                        .background(good ? Color.black : Look.pair(0xE5E5E5, 0x484848), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle(scale: 0.93))
                .disabled(!good)
                .accessibilityLabel(Text(verbatim: Labels.pick("就用这个名字", english: "Use this name")))
                .accessibilityIdentifier("folder.name.done")
            }
            .padding(.leading, 14).padding(.trailing, 10)
            .frame(minHeight: line)
            if let issue, !can || !name.isEmpty {
                Text(verbatim: issue).font(.footnote).foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 49).padding(.trailing, 18).padding(.bottom, 6)
                    .accessibilityIdentifier("folder.name.issue")
            }
        }
        .padding(.vertical, Self.air)
        .task {
            if name.isEmpty { name = workspace.wish?.name ?? workspace.saved["new_folder"].string() }
            // A field that has only just come may not take the keyboard at the first asking, or lose it again at once (NewChatSheet.write).
            var kept = 0
            for _ in 0..<50 where kept < 4 && pick.page == .name {
                kept = field == .name ? kept + 1 : 0
                field = .name
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
        }
    }

    private func accept() {
        let made = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pick.page == .name, options.offers("create_folder"), NewChatOptions.folderIssue(made) == nil else { return }
        workspace.chooseNewFolder(made)
        pick.shut()
    }
}

/// One line of the card. Its words stand exactly under those of the panel's rows.
private struct FolderLine: View {
    let label: String
    /// The folder it lies in, only where another one has the same name.
    var parent = ""
    var symbol: String? = nil
    var chosen = false
    var faint = false
    let height: CGFloat
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            HStack(spacing: 14) {
                Group {
                    if let symbol { Image(systemName: symbol).foregroundStyle(HomeInk.dim) } else { Color.clear }
                }
                .frame(width: 21)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(verbatim: label).fontWeight(chosen ? .semibold : .regular)
                        .foregroundStyle(faint ? HomeInk.dim : HomeInk.text)
                        .truncationMode(.middle).layoutPriority(1)
                    if !parent.isEmpty { Text(verbatim: parent).font(.subheadline).foregroundStyle(HomeInk.dim) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if chosen { Image(systemName: "checkmark").font(.system(size: 16, weight: .regular)).foregroundStyle(HomeInk.text) }
            }
            .padding(.leading, 14).padding(.trailing, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(FolderPress())
        .accessibilityLabel(Text(verbatim: parent.isEmpty ? label : label + "，" + parent))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The folders themselves, at first scrolled so that the chosen one can be seen. All lines have one height, so where any of them
/// stands is known without asking.
private struct FolderRows: View {
    let rows: [NewFolder]
    /// What is being looked for: other words begin at the top again.
    let words: String
    let chosen: String
    let line: CGFloat
    let height: CGFloat
    let fill: Color
    let scroll: FolderScroll
    let choose: (NewFolder) -> Void
    @State private var position: ScrollPosition

    init(rows: [NewFolder], words: String, chosen: String, line: CGFloat, height: CGFloat, fill: Color, scroll: FolderScroll,
         choose: @escaping (NewFolder) -> Void) {
        self.rows = rows
        self.words = words
        self.chosen = chosen
        self.line = line
        self.height = height
        self.fill = fill
        self.scroll = scroll
        self.choose = choose
        let index = rows.firstIndex { $0.id == chosen } ?? 0
        let start = index < Int(height / max(1, line)) ? 0 : CGFloat(index - 2) * line
        _position = State(initialValue: ScrollPosition(y: start))
    }

    var body: some View {
        let long = line * CGFloat(rows.count) > height + 1
        ScrollView {
            VStack(spacing: 0) {
                ForEach(rows) { folder in
                    FolderLine(label: folder.name, parent: folder.parent, chosen: folder.id == chosen, height: line) { choose(folder) }
                        .accessibilityIdentifier("folder:" + folder.name)
                }
            }
            .padding(.bottom, long ? 30 : 0)
        }
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in scroll.offset = y }
        .overlay(alignment: .bottom) {
            if long {
                LinearGradient(colors: [fill.opacity(0), fill], startPoint: .top, endPoint: .bottom)
                    .frame(height: 34).allowsHitTesting(false)
            }
        }
        .onChange(of: words) { position.scrollTo(edge: .top) }
    }
}
