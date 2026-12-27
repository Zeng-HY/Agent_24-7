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
    }

    struct Request: Equatable, Sendable {
        let scope: String
        let device: String?
        let text: String
    }

    private(set) var matches: [Match] = []
    private(set) var terms: [String] = []
    private(set) var request: Request?
    private var far: [Match] = []

    /// The view owns cancellation. Match the computer too, even when two computers have the very same names.
    func search(_ model: AppModel, request: Request) async {
        guard !Task.isCancelled else { return }
        if self.request?.scope != request.scope || self.request?.device != request.device { far = [] }
        self.request = request
        let query = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let singleLetter = query.count == 1 && query.first?.isLetter == true
            && query.range(of: #"\p{Latin}"#, options: .regularExpression) != nil
        guard !query.isEmpty, query.count < 20, !singleLetter else {
            terms = []
            far = []
            matches = []
            return
        }
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        show(model)
        for attempt in 0...3 {
            do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 250 : 1_000)) }
            catch { return }
            guard current(model, request) else { return }
            let found = await model.desk.find(query, limit: 8)
            guard current(model, request) else { return }
            far = (found?.hits ?? []).map { hit in
                let name = hit.name.isEmpty ? hit.item.title : hit.name
                return Match(id: hit.id, name: name, app: hit.item.app, item: hit.item)
            }
            show(model)
            if found?.pending != true { return }
        }
    }

    /// Keep the last reply in place while the computer catches up with the next keystroke.
    private func show(_ model: AppModel) {
        var results = local(model)
        var seen = Set(results.map(\.id))
        for match in far where seen.insert(match.id).inserted { results.append(match) }
        matches = results
    }

    private func current(_ model: AppModel, _ key: Request) -> Bool {
        !Task.isCancelled && request == key && key.scope == model.scope && key.device == model.device?.id
    }

    private func local(_ model: AppModel) -> [Match] {
        let board = model.home
        var results: [Match] = []
        var seen = Set<String>()
        func add(_ match: Match) {
            guard !seen.contains(match.id) else { return }
            let fields = [match.name, match.matter, match.item?.title ?? ""].joined(separator: " ")
            guard terms.allSatisfy({ fields.localizedCaseInsensitiveContains($0) }) else { return }
            seen.insert(match.id)
            results.append(match)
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
    let limit: Int
    let clear: () -> Void
    @State private var finder = Finder()
    @State private var changed = Date.distantPast
    @State private var opened = false

    var body: some View {
        let key = Finder.Request(scope: model.scope, device: model.device?.id, text: text)
        let shown = Array(finder.matches.prefix(limit).enumerated())
        VStack(spacing: 0) {
            // The best match stays nearest the field. Later matches grow above it, away from the finger.
            ForEach(shown.reversed(), id: \.element.id) { index, match in
                Button {
                    guard Date().timeIntervalSince(changed) > DeskAnswers.deaf, let request = finder.request,
                          request.scope == model.scope, request.device == model.device?.id else { return }
                    // On the first page what was looked for goes once the conversation covers it. In a conversation it goes first: later
                    // [PageBar.leaveOther] would keep it as a draft.
                    // What the computer has not made yet has a page, too; one that went wrong opens a sheet.
                    let page = match.item != nil || match.going.map { $0.item != nil || $0.job?.problem == false } == true
                    let covers = model.screen != .reading && !model.sideBySide && page
                    if covers { opened = true } else { clear() }
                    if let work = match.going { model.open(work) }
                    else if let item = match.item { model.open(item) }
                } label: {
                    FoundLine(model: model, match: match, terms: finder.terms)
                }
                .accessibilityIdentifier("home.found.\(index)")
            }
        }
        .padding(.horizontal, 12)
        .onChange(of: shown.map(\.element.id)) { changed = Date() }
        .task(id: key) { await finder.search(model, request: key) }
        .onDisappear { if opened { opened = false; clear() } }
        .onChange(of: text) { opened = false }
        // Turned back before it covered this page: what is written stays.
        .onChange(of: model.screen) { _, now in if now != .reading { opened = false } }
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
