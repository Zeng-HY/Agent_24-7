import SwiftUI
import TeleplyModel
import TeleplyState

@Observable final class Finder {
    struct Match: Identifiable {
        let id: String
        let name: String
        let app: String
        let item: DeskItem?
        var going: HomeGoing?
        var searchable = ""
        var waiting = false
        var fresh = false

        var matter: String {
            guard let item else { return going?.line ?? "" }
            if !item.matter.isEmpty { return item.matter }
            return item.title == name ? "" : item.title
        }

        var fields: String { [name, matter, item?.title ?? "", searchable].joined(separator: " ") }
    }

    struct Request: Equatable, Sendable {
        let scope: String
        let device: String?
        let text: String
        let searchOnly: Bool

        var limit: Int { searchOnly ? 8 : 5 }

        var searchable: Bool {
            guard !text.isEmpty else { return false }
            if searchOnly { return true }
            let singleLetter = text.count == 1 && text.first?.isLetter == true
                && text.range(of: #"\p{Latin}"#, options: .regularExpression) != nil
            return text.count < 20 && !singleLetter
        }

        @MainActor func belongs(to model: AppModel) -> Bool {
            guard let device, !device.isEmpty else { return false }
            return scope == model.scope && device == model.device?.id && device == model.desk.device
        }
    }

    /// A larger snapshot (40 → 400 rows) can have the same feed sequence.
    struct Version: Equatable {
        let run: String
        let seq: Int64
        let rows: Int
        let fromMemory: Bool
        let clicks: DeskClicks
        let hidden: Set<String>
        let away: String?
        let jobs: [NewJob]

        init(_ model: AppModel) {
            let book = model.homeFromMemory ? model.shelf.book : model.desk.book
            run = book.run
            seq = book.seq
            rows = book.order.count
            fromMemory = model.homeFromMemory
            clicks = model.desk.clicks
            hidden = model.hidden
            away = model.justPutAway?.id
            jobs = model.dockJobs
        }
    }

    private(set) var matches: [Match] = []
    private(set) var terms: [String] = []
    private(set) var request: Request?
    @ObservationIgnored private var version: Version?
    @ObservationIgnored private var index: [(match: Match, fields: String)] = []
    @ObservationIgnored private var near: [Match] = []
    @ObservationIgnored private var far: [Match] = []

    func update(_ model: AppModel, key: Request, version: Version) {
        guard key.belongs(to: model) else { return }
        if request?.scope != key.scope || request?.device != key.device {
            self.version = nil
            index = []
            far = []
        }
        guard request != key || self.version != version else { return }
        let changed = request != key
        request = key
        guard key.searchable else {
            terms = []
            near = []
            far = []
            matches = []
            return
        }
        if self.version != version {
            index = makeIndex(model)
            self.version = version
        }
        terms = key.text.split(whereSeparator: \.isWhitespace).map(String.init)
        near = []
        var seen = Set<String>()
        for entry in index where !seen.contains(entry.match.id) && containsTerms(entry.fields) {
            seen.insert(entry.match.id)
            near.append(entry.match)
            if near.count == 100 { break }
        }
        // Keep only still-matching rows while waiting for the next reply.
        if changed { far = far.filter { containsTerms($0.fields) } }
        show()
    }

    private func containsTerms(_ fields: String) -> Bool {
        terms.allSatisfy { fields.localizedCaseInsensitiveContains($0) }
    }

    /// Only a change of query or computer restarts the debounce and pending retries.
    func search(_ model: AppModel, request: Request) async {
        guard request.searchable else { return }
        for attempt in 0...3 {
            do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 1_000)) }
            catch { return }
            guard current(model, request) else { return }
            let found = await model.desk.find(request.text, limit: 100)
            guard current(model, request) else { return }
            far = (found?.hits ?? []).map { hit in
                let name = hit.item.title.isEmpty ? hit.name : hit.item.title
                return Match(id: hit.id, name: name, app: hit.item.app, item: hit.item)
            }
            show()
            if found?.pending != true { return }
        }
    }

    private func show() {
        var results = near
        var seen = Set(results.map(\.id))
        for match in far where seen.insert(match.id).inserted { results.append(match) }
        matches = results
    }

    private func current(_ model: AppModel, _ key: Request) -> Bool {
        !Task.isCancelled && request == key && key.belongs(to: model)
    }

    private func makeIndex(_ model: AppModel) -> [(match: Match, fields: String)] {
        let directory = model.homeDirectory(order: .newest, group: .state, extra: [:], previous: [:])
        var results: [(match: Match, fields: String)] = []
        func add(_ match: Match) {
            results.append((match, match.fields))
        }
        for topic in directory.active + directory.quiet {
            add(Match(id: topic.id, name: topic.title, app: topic.item.app, item: topic.item, searchable: topic.fields,
                      waiting: topic.status == .waiting, fresh: topic.unread))
        }
        for job in directory.jobs {
            add(Match(id: job.id, name: job.name, app: job.app, item: nil, going: job))
        }
        return results
    }
}

struct BarFind: View {
    let model: AppModel
    let text: String
    let searchOnly: Bool
    let clear: () -> Void
    @State private var finder = Finder()
    @Environment(HomeState.self) private var page: HomeState?

    var body: some View {
        let key = Finder.Request(scope: model.scope, device: model.device?.id,
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines), searchOnly: searchOnly)
        let version = Finder.Version(model)
        let filtered = finder.matches.filter { match in
            guard let page, !page.included.isEmpty else { return true }
            guard let item = match.item else { return page.allows(match.app) }
            let root = page.root(of: item, model: model)
            return page.allows(String(root.prefix { $0 != ":" }))
        }
        let visible: ArraySlice<Finder.Match> = finder.request == key && key.belongs(to: model) ? filtered.prefix(key.limit) : []
        VStack(spacing: 0) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, match in
                Button {
                    guard finder.request == key, key.belongs(to: model) else { return }
                    clear()
                    if let work = match.going { model.open(work) }
                    else if let item = match.item { model.open(item) }
                } label: {
                    FoundLine(model: model, match: match, terms: finder.terms)
                }
                .accessibilityIdentifier("home.found.\(index)")
            }
        }
        .padding(.horizontal, 12)
        .onChange(of: version) { finder.update(model, key: key, version: version) }
        .task(id: key) {
            guard !Task.isCancelled else { return }
            finder.update(model, key: key, version: version)
            await finder.search(model, request: key)
        }
    }
}

private struct FoundLine: View {
    let model: AppModel
    let match: Finder.Match
    let terms: [String]

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 46)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlighted).scaledFont(16).lineLimit(1)
                    .accessibilityLabel(Text(verbatim: spokenName))
                if !match.matter.isEmpty {
                    Text(verbatim: match.matter).scaledFont(14).foregroundStyle(Look.onBlackDim).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let item = match.item {
                let time = DeskWords.time(model.desk.record(item.key), item, now: model.desk.clock)
                Text(verbatim: time).scaledFont(13).monospacedDigit().foregroundStyle(Look.onBlackDim).lineLimit(1)
            }
        }
        .padding(.trailing, 8)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var spokenName: String {
        if match.waiting { return LF("%@，等你回答", match.name) }
        if match.fresh { return LF("%@，做完了，还没看", match.name) }
        return match.name
    }

    @ViewBuilder private var icon: some View {
        SourceMark(app: match.app, size: 18, color: Look.onBlackDim)
    }

    private var highlighted: AttributedString {
        var result = AttributedString(match.name)
        for term in terms {
            var start = result.startIndex
            while start < result.endIndex, let range = result[start...].range(of: term, options: .caseInsensitive) {
                result[range].inlinePresentationIntent = .stronglyEmphasized
                guard range.upperBound > start else { break }
                start = range.upperBound
            }
        }
        return result
    }
}


struct HomeSearchBox: View {
    @Bindable var state: HomeState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            GiltDisc(symbol: "chevron.left", label: L("返回"), size: 50) { close() }
                .accessibilityIdentifier("home.search.back")
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(HomeInk.dim)
                TextField("搜索", text: $state.find)
                    .focused($focused).tint(Gilt.gold)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).onSubmit { focused = false }
                    .accessibilityIdentifier("home.field")
                if !state.find.isEmpty {
                    Button { state.find = ""; focused = true } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("清空")
                }
            }
            .padding(.leading, 18).padding(.trailing, 6)
            .frame(minHeight: 50).glassEffect(.regular, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.vertical, 6)
        .onAppear { focused = true }
        .accessibilityAction(.escape) { close() }
    }

    private func close() {
        focused = false
        state.find = ""
        state.searching = false
        state.rest()
    }
}

struct HomeSearch: View {
    let model: AppModel
    @Environment(HomeState.self) private var state
    @State private var remote: [DeskHit] = []
    @State private var answered: Finder.Request?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        let key = Finder.Request(scope: model.scope, device: model.device?.id,
                                 text: state.find.trimmingCharacters(in: .whitespacesAndNewlines), searchOnly: true)
        let terms = key.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = results(key, terms)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                    HomeTopicRow(model: model, topic: match, searchIndex: index, terms: terms)
                }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if failed { Text("只显示本机结果").font(.footnote).foregroundStyle(HomeInk.dim) }
            }
            .padding(.horizontal, 24).padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if !terms.isEmpty && matches.isEmpty && !loading { ContentUnavailableView.search(text: key.text) }
        }
        .task(id: key) {
            failed = false
            loading = key.searchable
            guard key.searchable else { remote = []; answered = nil; return }
            for attempt in 0...3 {
                do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 1000)) } catch { return }
                guard key.belongs(to: model) else { loading = false; failed = true; return }
                let result = await model.desk.find(key.text, limit: 200)
                guard !Task.isCancelled, key.belongs(to: model) else { return }
                answered = key
                remote = result?.hits ?? []
                failed = result == nil
                if result?.pending != true { break }
            }
            loading = false
        }
    }

    private func results(_ key: Finder.Request, _ terms: [String]) -> [HomeTopic] {
        let data = state.directory
        var matches = data.search(terms).filter { state.shows($0) }
        guard key == answered && key.belongs(to: model) else { return matches }
        var seen = Set(matches.map(\.id))
        for hit in remote where !model.hidden.contains(hit.id) && !model.homeAway.contains(hit.row) {
            let root = state.root(of: hit.item, model: model)
            let app = data.topics[root]?.item.app ?? String(root.prefix { $0 != ":" })
            guard state.allows(app), !model.hidden.contains(root), !model.homeAway.contains("thread:" + root),
                  seen.insert(root).inserted else { continue }
            if let main = data.topics[root] {
                matches.append(main)
            } else {
                let chat = state.known?[root]
                let rec = model.desk.record(root)
                let item = root == hit.id ? hit.item : DeskItem(key: root, title: chat?.title ?? rec?.title ?? hit.name)
                matches.append(HomeTopic(item, record: rec, chat: chat, down: model.desk.down, previous: [hit.name]))
            }
        }
        return matches
    }
}
