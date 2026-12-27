import SwiftUI
import TeleplyModel
import TeleplyState

struct ThingRow: View, Equatable {
    let model: AppModel
    let state: HomeState
    let thing: HomeThing
    let face: PaperFace
    let draft: String?
    let entries: [ThingEntry]?
    let whole: Bool
    let offset: Int64
    let madeFrom: Int
    @Environment(HoldStage.self) private var stage
    @Environment(\.homeMoving) private var moving
    @Environment(\.homePictures) private var pictures
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var still

    /// SwiftUI may compare these off the main actor. The model and the page are the same for every row.
    nonisolated static func == (lhs: ThingRow, rhs: ThingRow) -> Bool {
        lhs.thing == rhs.thing && lhs.face == rhs.face && lhs.draft == rhs.draft
            && lhs.entries == rhs.entries && lhs.whole == rhs.whole
            && lhs.offset == rhs.offset && lhs.madeFrom == rhs.madeFrom
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                main
                    .background { if entries != nil { connector(fromMiddle: true) } }
                if thing.fresh && !thing.made.isEmpty {
                    files
                        .background { if entries != nil { connector(fromMiddle: false) } }
                }
            }
            .modifier(PullAside(model: model, state: state, row: thing.row))
            if let entries {
                Conversations(model: model, state: state, entries: entries, whole: whole, row: thing.row, tap: tap)
                    .background { connector(fromMiddle: false) }
                    // The rows below need a moment to make room: until then these would be written over them.
                    .transition(still ? .identity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.1)),
                                                                removal: .opacity.animation(.easeOut(duration: 0.1))))
            }
        }
        .transaction { if still { $0.animation = nil } }
    }

    private func tap(_ action: @escaping () -> Void) -> () -> Void {
        state.tap(stage, action)
    }

    private var main: some View {
        Button(action: tap { model.open(thing.top) }) {
            HStack(spacing: 16) {
                PaperView(face: face, name: thing.name, app: thing.top.app, size: .row,
                          fresh: thing.fresh, stacked: thing.count > 1,
                          picture: { await model.desk.picture($0, $1) })
                    .frame(width: 48, height: 56)
                    .homePicture("thing|" + thing.id, in: pictures)
                    .accessibilityHidden(true)
                title
                time
            }
            .padding(.leading, 12).padding(.trailing, 14).padding(.vertical, 6)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(ThingPress())
        .accessibilityIdentifier("home.thing." + thing.row.place)
        .accessibilityAction(named: Text("收起来")) {
            guard state.settled else { return }
            state.close()
            model.putAway(thing.row)
        }
        .holdToSay { _ in
            var target = homeTarget(thing, model, state, moving)
            // The swipe already has its own action. The hold supplies the other menu entries to assistive controls.
            if voiceOver || switchControl { target.actions.removeAll { $0.id == "away" } }
            return target
        }
        .overlay(alignment: .bottomTrailing) {
            if thing.count > 1 { unfold.padding(.trailing, 14) }
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: thing.name)
                .scaledFont(17, thing.fresh ? .semibold : .regular, lineHeight: 23 / 17)
                .foregroundStyle(Look.ink)
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            sentence
                .scaledFont(14.5, relativeTo: .subheadline, lineHeight: 21 / 14.5)
                .foregroundStyle(thing.fresh ? Look.ink2 : Look.dim)
                .lineLimit(1)
        }
        .multilineTextAlignment(.leading)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var sentence: some View {
        if let draft, !draft.isEmpty {
            HStack(spacing: 4) {
                Text("[草稿]").foregroundStyle(Look.danger)
                Text(verbatim: draft)
            }
            .accessibilityLabel(Text(LF("草稿：%@", draft)))
        } else if !thing.line.isEmpty {
            Text(verbatim: thing.line)
        }
    }

    private var time: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 4) {
                if thing.pinned {
                    Image(systemName: "pin.fill").scaledFont(13, relativeTo: .caption)
                        .accessibilityLabel(Text("置顶的"))
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let now = Int64(context.date.timeIntervalSince1970 * 1_000) + offset
                    Text(verbatim: DeskWords.clock(thing.at, now: now))
                        .scaledFont(13, relativeTo: .caption)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.45)
                }
            }
            .foregroundStyle(Look.dim)
            .frame(minHeight: 20)
            .padding(.top, 7)
            // The overlay reaches into the bottom padding. Reserve its width even for a short time.
            if thing.count > 1 { Color.clear.frame(width: 44, height: 29) }
        }
        .frame(maxWidth: typeSize.isAccessibilitySize ? 98 : nil, minHeight: 56, alignment: .topTrailing)
        .layoutPriority(1)
    }

    private var unfold: some View {
        Button(action: tap { state.toggle(thing.row, model) }) {
            HStack(spacing: 3) {
                Text(verbatim: String(thing.count))
                Image(systemName: entries == nil ? "chevron.down" : "chevron.up")
            }
            .scaledFont(13, .medium, relativeTo: .caption)
            .foregroundStyle(Look.dim)
            .lineLimit(1).minimumScaleFactor(0.5)
            .frame(width: 44, height: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(Text(LF("%lld 个对话", thing.count)))
        .accessibilityValue(Text(LK(entries == nil ? "已收起" : "已展开")))
        .accessibilityIdentifier("home.unfold." + thing.row.id)
    }

    private var files: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 0) { chips }
        }
        .padding(.leading, 76).padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(Array(thing.made.prefix(2).enumerated()), id: \.element.id) { index, made in
            MadeChip(file: made.file, open: tap { model.openMade(made) })
                .accessibilityIdentifier("home.made.\(madeFrom + index)")
        }
        if thing.made.count > 2 {
            Button(action: tap { model.open(thing.top) }) {
                Text(verbatim: "+\(thing.made.count - 2)")
                    .scaledFont(14, relativeTo: .subheadline)
                    .foregroundStyle(Look.ink)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 44, minHeight: 34)
                    .background(Look.float, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .accessibilityIdentifier("home.moreMade." + thing.row.id)
        }
    }

    private func connector(fromMiddle: Bool) -> some View {
        GeometryReader { proxy in
            Rectangle().fill(Look.line).frame(width: 1.5)
                .padding(.top, fromMiddle ? proxy.size.height / 2 : 0)
                .padding(.leading, 36 - 0.75)
        }
        .allowsHitTesting(false)
    }
}

private struct ThingPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Look.press : Color.clear,
                        in: RoundedRectangle(cornerRadius: Look.rowRadius))
    }
}

private struct Conversations: View {
    let model: AppModel
    let state: HomeState
    let entries: [ThingEntry]
    let whole: Bool
    let row: DeskRow
    let tap: (@escaping () -> Void) -> () -> Void
    @State private var more = false

    var body: some View {
        let shown = more || entries.count <= 13 ? entries.count : 12
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries.prefix(shown)) { entry in
                ThingLine(model: model, entry: entry, open: tap { model.open(entry.item) })
                    .accessibilityIdentifier("home.line." + entry.item.key)
            }
            if !whole {
                // The computer still has to send these. Their place is kept: the row grows only once.
                ForEach(0..<max(0, HomeState.lines(row.count) - shown), id: \.self) { _ in
                    Capsule().fill(Look.float).frame(width: 150, height: 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityHidden(true)
            } else if shown < entries.count {
                Button(action: tap {
                    state.moved = Date()
                    state.arrange?(row, entries.count - 13) { more = true }
                }) {
                    Text(verbatim: LF("还有 %lld 个", entries.count - 12))
                        .scaledFont(15, relativeTo: .subheadline)
                        .foregroundStyle(Look.dim)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ThingPress())
                .accessibilityIdentifier("home.moreLines." + row.id)
            }
        }
        .padding(.leading, 52).padding(.trailing, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
