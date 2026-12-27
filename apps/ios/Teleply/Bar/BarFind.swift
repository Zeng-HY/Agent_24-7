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
        var paper: HomeThing?
        var ring = AgentDisc.Ring.none

        var matter: String {
            guard let item else { return going?.line ?? "" }
            if !item.matter.isEmpty { return item.matter }
            return item.title == name ? "" : item.title
        }

        var fields: String { [name, matter, item?.title ?? ""].joined(separator: " ") }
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
            if near.count == key.limit { break }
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
            let found = await model.desk.find(request.text, limit: 8)
            guard current(model, request) else { return }
            far = (found?.hits ?? []).map { hit in
                let name = hit.name.isEmpty ? hit.item.title : hit.name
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
        let board = model.home
        var results: [(match: Match, fields: String)] = []
        func add(_ match: Match) {
            results.append((match, match.fields))
        }
        for ask in board.asks {
            add(Match(id: ask.id, name: ask.name, app: ask.item.app, item: ask.item, ring: .ask))
        }
        for work in board.going {
            let ring: AgentDisc.Ring = work.part.map { .part($0) } ?? .turning
            add(Match(id: work.id, name: work.name, app: work.app, item: work.item, going: work, ring: ring))
        }
        for thing in board.things {
            add(Match(id: thing.top.key, name: thing.name, app: thing.top.app, item: thing.top, paper: thing))
        }
        for row in model.desk.book.list {
            for item in row.items {
                let name = row.name.isEmpty ? item.title : row.name
                add(Match(id: item.key, name: name, app: item.app, item: item))
            }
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

    var body: some View {
        let key = Finder.Request(scope: model.scope, device: model.device?.id,
                                 text: text.trimmingCharacters(in: .whitespacesAndNewlines), searchOnly: searchOnly)
        let version = Finder.Version(model)
        let visible: ArraySlice<Finder.Match> = finder.request == key && key.belongs(to: model) ? finder.matches.prefix(key.limit) : []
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
        if match.ring == .ask { return LF("%@，等你回答", match.name) }
        if match.paper?.fresh == true { return LF("%@，做完了，还没看", match.name) }
        return match.name
    }

    @ViewBuilder private var icon: some View {
        if let paper = match.paper {
            PaperView(face: model.face(of: paper), name: match.name, app: match.app, size: .title, fresh: paper.fresh) {
                await model.desk.picture($0, $1)
            }
            .accessibilityHidden(true)
        } else {
            AgentDisc(app: match.app, size: 34, ring: match.ring, onBlack: true)
                .accessibilityHidden(true)
        }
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
