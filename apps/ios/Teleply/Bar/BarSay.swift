import SwiftUI
import TeleplyModel
import TeleplyState

struct BarSay: View {
    let model: AppModel
    let words: SayBox.Words
    /// The words stood on the other page a moment ago: here they are as high from the start.
    var arrives = false
    private static var last: (id: String, height: CGFloat) = ("", 0)
    @Environment(BarButtons.self) private var buttons
    @Environment(HoldStage.self) private var stage

    private var name: String {
        let app = Labels.sourceName(words.target.app, catalog: model.catalog)
        switch words.target {
        case .fresh: return L("新的一件") + " · " + app
        case .chat(let item, _), .answer(let item, _):
            if let title = model.row(of: item.key)?.name, !title.isEmpty { return title }
            return item.title
        case .hand: return LF("交给 %@", app)
        }
    }

    private var quote: String {
        switch words.target {
        case .chat(_, let passage), .hand(_, _, let passage): return String(passage.prefix(24))
        default: return ""
        }
    }

    var body: some View {
        BlackBar(from: arrives && Self.last.id == words.id ? Self.last.height : buttons.panel) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    AgentDisc(app: words.target.app, size: 36, onBlack: true)
                        .accessibilityHidden(true)
                    Text(verbatim: name).scaledFont(16, .semibold).lineLimit(2)
                }
                if !quote.isEmpty {
                    Text(verbatim: quote).scaledFont(13).foregroundStyle(Look.onBlackDim).lineLimit(1)
                }
                transcript
                if case .failed(let reason) = words.stage {
                    Text(verbatim: reason).scaledFont(16).foregroundStyle(Look.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { Self.last = (words.id, $0) }
        } row: {
            controls.padding(.horizontal, 16)
        }
        .id(words.id)
        .accessibilityIdentifier("say.line")
        .onAppear {
            if words.stage == .counting {
                AccessibilityNotification.Announcement(words.text + " " + L("3 秒后发出去")).post()
            }
        }
    }

    /// Let SwiftUI measure five lines in the actual font and language, including explicit line breaks.
    private var transcript: some View {
        Text(verbatim: words.text)
            .lineLimit(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44)
            .hidden()
            .overlay {
                ScrollView {
                    if words.stage == .counting {
                        Button {
                            if model.sayBox.words?.id == words.id { model.sayBox.go() }
                        } label: { spoken }
                    } else {
                        spoken
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .scaledFont(17)
    }

    private var spoken: some View {
        Text(verbatim: words.text)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var controls: some View {
        switch words.stage {
        case .counting:
            HStack(spacing: 10) {
                cancel
                edit
                Spacer(minLength: 0)
                if words.until == 0 {
                    Text("正在认字").scaledFont(14).foregroundStyle(Look.onBlackDim)
                }
                Countdown(until: words.until)
            }
        case .going:
            HStack {
                Spacer()
                DeskRing(size: 32, color: Look.onBlack)
            }
        case .failed:
            HStack(spacing: 10) {
                Button {
                    if model.sayBox.words?.id == words.id { model.sayBox.retry() }
                } label: { label(L("再试")) }
                .accessibilityIdentifier("say.again")
                edit
                Spacer(minLength: 0)
                cancel
            }
        }
    }

    private var cancel: some View {
        Button {
            if model.sayBox.words?.id == words.id { model.sayBox.take() }
        } label: { label(L("不发")).foregroundStyle(Look.onBlackDim) }
        .accessibilityIdentifier("say.stop")
    }

    private var edit: some View {
        Button {
            guard model.sayBox.words?.id == words.id, let taken = model.sayBox.take() else { return }
            stage.typed = HeldWords(target: taken.target, text: taken.text)
        } label: { label(L("改一下")) }
        .accessibilityIdentifier("say.change")
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .scaledFont(16, .semibold)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

private struct Countdown: View {
    let until: Int64
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: still ? 1 : nil, paused: until == 0)) { context in
            let left = Double(until) / 1_000 - context.date.timeIntervalSince1970
            let part = until == 0 ? 0 : min(1, max(0, 1 - (still ? ceil(left) : left) / 3))
            ZStack {
                Circle().stroke(Look.onBlack.opacity(0.22), lineWidth: 2.8)
                Circle().trim(from: 0, to: CGFloat(part))
                    .stroke(Look.onBlack, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1.4)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}
