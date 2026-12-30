import SwiftUI
import TeleplyModel
import TeleplyState

/// One conversation the search found.
struct FoundRow: View {
    let model: AppModel
    let topic: HomeTopic
    let index: Int
    let terms: [String]
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(MadeOpening.self) private var opening
    @Environment(Chrome.self) private var chrome
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let count = max(page.directory.children[topic.id]?.count ?? 0, topic.childCount)
        HStack(spacing: 0) {
            Button(action: stage.tap {
                guard !model.hidden.contains(topic.id) else { return }
                chrome.closeDrawer()
                if model.openItem?.key != topic.id { model.open(topic.item) }
            }) { line }
            .accessibilityIdentifier("home.found.\(index)")
            .holdToSay(after: 0.38) { _ in homeTarget(topic, model, page, opening) }
            if count > 0 {
                Button(action: stage.tap { page.childrenOf = topic }) {
                    Text(verbatim: String(count))
                        .scaledFont(14, .medium).monospacedDigit().foregroundStyle(HomeInk.dim)
                        .padding(.leading, 12)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: LF("%lld 个子任务", count)))
                .accessibilityIdentifier("home.found.children.\(index)")
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 7)
        .foregroundStyle(HomeInk.text)
    }

    private var stamp: String { DeskWords.clock(topic.at, now: model.desk.clock) }

    private var title: some View {
        HStack(alignment: .center, spacing: 6) {
            SourceMark(app: topic.item.app, size: 17)
                .overlay(alignment: .leading) {
                    if topic.unread { Circle().fill(Look.fresh).frame(width: 8, height: 8).offset(x: -14) }
                }
            Text(highlight(topic.title))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: model.catalog.name(topic.item.app) + " " +
            (topic.unread ? LF("%@，做完了，还没看", topic.title) : topic.title)))
    }

    private var line: some View {
        let metadata = topic.models + " " + topic.aliases.joined(separator: " ")
        let detailed = terms.contains { metadata.localizedCaseInsensitiveContains($0) }
            || (index == 0 && !metadata.trimmingCharacters(in: .whitespaces).isEmpty)
        let draft = model.drafts[topic.id] ?? ""
        let preview = !draft.isEmpty && topic.status == .quiet && !detailed ? L("草稿") + " · " + draft : topic.line
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                title.scaledFont(detailed && index == 0 ? 21 : 17.5, topic.unread ? .bold : .semibold)
                    .lineLimit(size.isAccessibilitySize ? nil : 1)
                Spacer(minLength: 0)
                if let mark = topic.mark {
                    StateSign(mark: mark, part: topic.record?.part)
                } else if !size.isAccessibilitySize {
                    if topic.pinned { Image(systemName: "pin").font(.caption).foregroundStyle(HomeInk.dim) }
                    Text(verbatim: stamp).scaledFont(14).foregroundStyle(HomeInk.dim).lineLimit(1).layoutPriority(1)
                }
            }
            if detailed && !topic.models.isEmpty {
                Text(highlight(topic.models))
                    .scaledFont(15).foregroundStyle(HomeInk.dim)
            }
            if detailed && !topic.aliases.isEmpty {
                Label { Text(highlight(topic.aliases.joined(separator: "，"))) } icon: { Image(systemName: "tag") }
                    .scaledFont(14).foregroundStyle(HomeInk.dim)
            }
            if !detailed || terms.contains(where: { preview.localizedCaseInsensitiveContains($0) }) {
                Text(highlight(preview)).lineLimit(size.isAccessibilitySize ? nil : 1)
                    .scaledFont(14.5).foregroundStyle(topic.unread || topic.status == .waiting ? HomeInk.text : HomeInk.dim)
            }
            if size.isAccessibilitySize && topic.status == .quiet { Text(verbatim: stamp).scaledFont(14).foregroundStyle(HomeInk.dim) }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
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
}
