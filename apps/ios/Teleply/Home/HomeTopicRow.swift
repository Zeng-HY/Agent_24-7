import SwiftUI
import TeleplyModel
import TeleplyState

extension EnvironmentValues {
    @Entry var homeAnimating = true
}

struct HomeIndicator: View {
    let topic: HomeTopic
    var compact = false
    var offset: Int64 = 0
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.homeAnimating) private var animate

    var body: some View {
        let size: CGFloat = compact ? 18 : 50
        Group {
            switch topic.status {
            case .waiting:
                Image(systemName: "questionmark").font(compact ? .caption.bold() : .title2.bold())
                    .foregroundStyle(HomeInk.paper).frame(width: size, height: size)
                    .background(HomeInk.text, in: Circle())
                    .accessibilityLabel("等你回答")
            case .checking:
                Image(systemName: "arrow.clockwise").foregroundStyle(HomeInk.dim)
                    .frame(width: size, height: size).overlay(Circle().stroke(HomeInk.dim, lineWidth: 2))
                    .accessibilityLabel("待核实，再问一次")
            case .running:
                progress.frame(width: size, height: size)
            case .quiet:
                EmptyView()
            }
        }
    }

    private var progress: some View {
        let plan = topic.record?.plan?.count
        let total = plan?.total ?? 0
        let part = total > 0 ? CGFloat(plan?.done ?? 0) / CGFloat(total) : 0.24
        let stopping = topic.record?.stopping == true
        let rotate = animate && !still && (total <= 0 || stopping)
        return ZStack {
            Circle().strokeBorder(HomeInk.track, lineWidth: 3)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !rotate)) { time in
                let turns = rotate ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : 0
                Circle().inset(by: 1.5).trim(from: 0, to: stopping ? 0.35 : max(0.03, min(1, part)))
                    .stroke(Gilt.gold, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(360 * turns - 90))
            }
            if !compact {
                if stopping { Image(systemName: "stop").accessibilityLabel("正在停下") }
                else if let plan, total > 0 { Text(verbatim: plan.short) }
                else {
                    TimelineView(.periodic(from: .now, by: 60)) { time in
                        let start = topic.record?.started ?? 0
                        let elapsed = Int64(time.date.timeIntervalSince1970 * 1000) + offset - start
                        if start > 0 && elapsed >= 60_000 {
                            Text(verbatim: "\(elapsed / 60_000)" + (Labels.pick("分", english: "m")))
                        } else { Image(systemName: "ellipsis") }
                    }
                }
            }
        }
        .scaledFont(14, .semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: topic.line + (plan.map { " " + $0.short } ?? "")))
    }
}

struct HomeTopicRow: View {
    let model: AppModel
    let topic: HomeTopic
    var grid = false
    var activeIndex: Int?
    var searchIndex: Int?
    var terms: [String] = []
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(MadeOpening.self) private var opening
    @Environment(\.homeMoving) private var moving
    @Environment(\.dynamicTypeSize) private var size

    private var tile: Bool { grid && activeIndex == nil && topic.status == .quiet }
    private var place: String {
        guard let row = topic.row, !row.id.hasPrefix("thread:"), row.items.first?.key == topic.id else { return topic.id }
        return row.place
    }

    private var identifier: String {
        if let searchIndex { return "home.found.\(searchIndex)" }
        if grid {
            let kind = topic.status == .waiting ? "ask|" : tile ? "thing|" : "going|"
            return "all.tile." + kind + (tile ? place : topic.id)
        }
        return "home.thing." + place
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: stage.tap {
                    guard page.directory.topics[topic.id] != nil || searchIndex != nil else { return }
                    if model.openItem?.key != topic.id { model.open(topic.item) }
                }) {
                    if tile { cell } else { line }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(identifier)
                .holdToSay(after: 0.38) { _ in target() }
                if topic.status != .quiet {
                    Button(action: stage.tap { statusAction() }) {
                        HomeIndicator(topic: topic, offset: model.desk.book.offset)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(activeIndex.map { "home.capsule.\($0)" } ?? "home.status." + topic.id)
                }
            }
            if !tile {
                HStack(spacing: 10) {
                    ChildButton(model: model, topic: topic, glass: searchIndex != nil)
                    if let file = topic.record?.made.first(where: { !$0.rest }) {
                        Button {
                            if let thing = thing(), thing.made.count > 1 { opening.sheet = thing }
                            else { opening.open(HomeMade(item: topic.item, file: file), in: model) }
                        } label: {
                            Label(file.name, systemImage: "paperclip").font(.footnote).lineLimit(1).frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("home.paper." + place)
                    }
                }
                .buttonStyle(.plain).foregroundStyle(HomeInk.dim)
            }
        }
        .padding(.vertical, tile ? 0 : 7)
        .foregroundStyle(HomeInk.text)
    }

    private var stamp: String {
        let at = page.order == .created && topic.created > 0 ? topic.created : topic.at
        return DeskWords.clock(at, now: model.desk.clock)
    }

    private var cell: some View {
        VStack(alignment: .leading, spacing: 7) {
            title.scaledFont(15, topic.unread ? .bold : .medium)
                .lineLimit(size.isAccessibilitySize ? nil : 2)
            HStack(spacing: 5) {
                mark
                if topic.pinned { Image(systemName: "pin") }
                Text(verbatim: stamp).lineLimit(1)
            }.font(.caption).foregroundStyle(HomeInk.dim)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(highlight(topic.title))
            .overlay(alignment: .leading) {
                if topic.unread { Circle().frame(width: 6, height: 6).offset(x: -14) }
            }
            .accessibilityLabel(Text(verbatim: topic.unread ? LF("%@，做完了，还没看", topic.title) : topic.title))
    }

    private var mark: some View {
        SourceMark(app: topic.item.app, size: 14, color: HomeInk.dim)
            .accessibilityHidden(false)
            .accessibilityLabel(Text(verbatim: model.catalog.name(topic.item.app)))
    }

    private var line: some View {
        let metadata = topic.models + " " + topic.aliases.joined(separator: " ")
        let detailed = searchIndex != nil && (terms.contains { metadata.localizedCaseInsensitiveContains($0) } || (searchIndex == 0 && !metadata.trimmingCharacters(in: .whitespaces).isEmpty))
        let draft = model.drafts[topic.id] ?? ""
        let preview = !draft.isEmpty && topic.status == .quiet && !detailed ? L("草稿") + " · " + draft : topic.line
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                title.scaledFont(detailed && searchIndex == 0 ? 21 : 17.5, topic.unread ? .bold : .semibold)
                    .lineLimit(size.isAccessibilitySize ? nil : 1)
                Spacer(minLength: 0)
                if topic.status == .quiet && !size.isAccessibilitySize {
                    if topic.pinned { Image(systemName: "pin").font(.caption).foregroundStyle(HomeInk.dim) }
                    Text(verbatim: stamp).scaledFont(14).foregroundStyle(HomeInk.dim).lineLimit(1).layoutPriority(1)
                }
            }
            if detailed && !topic.models.isEmpty {
                HStack(spacing: 6) { mark; Text(highlight(topic.models)) }
                    .scaledFont(15).foregroundStyle(HomeInk.dim)
            }
            if detailed && !topic.aliases.isEmpty {
                Label { Text(highlight(topic.aliases.joined(separator: "，"))) } icon: { Image(systemName: "tag") }
                    .scaledFont(14).foregroundStyle(HomeInk.dim)
            }
            if (page.preview || searchIndex != nil || topic.status != .quiet) &&
                (!detailed || terms.contains(where: { preview.localizedCaseInsensitiveContains($0) })) {
                HStack(spacing: 6) {
                    mark
                    Text(highlight(preview)).lineLimit(size.isAccessibilitySize ? nil : 1)
                }
                .scaledFont(14.5).foregroundStyle(topic.unread || topic.status == .waiting ? HomeInk.text : HomeInk.dim)
            }
            if size.isAccessibilitySize && topic.status == .quiet { Text(verbatim: stamp).font(.caption) }
        }
        .frame(maxWidth: .infinity, minHeight: page.preview ? 52 : 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func highlight(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for term in terms where !term.isEmpty {
            var start = result.startIndex
            while start < result.endIndex, let match = result[start...].range(of: term, options: .caseInsensitive) {
                result[match].inlinePresentationIntent = .stronglyEmphasized
                result[match].foregroundColor = HomeInk.text
                guard match.upperBound > start else { break }
                start = match.upperBound
            }
        }
        return result
    }

    private func statusAction() {
        if topic.status == .checking { model.desk.recheck(topic.id) }
        else if topic.status == .waiting && topic.record?.cards.isEmpty == false && topic.record?.cards.first?.kind != "approval" && !grid && !page.searching {
            page.asking = topic.id
            page.foldedByHand = ""
            page.scrolledAway = false
        } else { model.open(topic.item) }
    }

    private func thing() -> HomeThing? {
        guard let row = topic.row else { return nil }
        let made = (topic.record?.made ?? []).filter { !$0.rest }.map { HomeMade(item: topic.item, file: $0) }
        return HomeThing(row: row, top: topic.item, record: topic.record, name: topic.title, line: topic.line,
                         fresh: topic.unread, at: topic.at, made: made)
    }

    private func target() -> HoldTarget {
        var target = HoldTarget(id: topic.id, what: .chat(topic.item, quote: ""), name: topic.title)
        if let ask = page.directory.asks.first(where: { $0.id == topic.id }) {
            target = homeTarget(ask, page)
        } else if topic.status == .running {
            let going = HomeGoing(id: topic.id, app: topic.item.app, name: topic.title, row: topic.row, item: topic.item)
            if let work = homeTarget(going, model, page) { target = work }
        } else if let thing = thing() {
            target = homeTarget(thing, model, page, moving, opening)
        }
        if let row = topic.row, row.count > 1 && !row.id.hasPrefix("thread:") {
            // On a grouped legacy server these three requests affect the whole object.
            target.actions = target.actions.map { action in
                guard ["away", "pin", "rename"].contains(action.id) else { return action }
                return HoldAction(id: action.id, title: action.title + " · " + LF("%lld 个对话", row.count),
                                  symbol: action.symbol, danger: action.danger, run: action.run)
            }
        }
        if topic.status == .quiet && topic.item.kind.isEmpty && model.catalog.can(topic.item.app, { $0.archive }) {
            target.actions.append(HoldAction(id: "archive", title: L("归档"), symbol: "archivebox") {
                model.archive(model.chat(of: topic.item))
            })
        }
        return target
    }
}
