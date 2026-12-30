import SwiftUI
import TeleplyModel
import TeleplyState

/// What SpokenBar shows at a place right now. A card takes the place of the page's own bottom; a line stands above it.
enum SpokenStand { case card, line, none }

func spokenStand(_ model: AppModel, _ stage: HoldStage, _ page: HomeState, at place: BarPlace, beside: Bool) -> SpokenStand {
    if let words = model.sayBox.words, barPlace(model, stage, beside: beside, about: words.target) == place { return .card }
    if page.typing == place, page.aim != nil { return .card }
    if barPlace(model, stage, beside: beside, about: nil) == place, barLine(model, stage) != nil { return .line }
    return leftWords(model, stage, page, at: place, beside: beside) == nil ? .none : .line
}

/// Words written for a conversation and left lying when the keyboard went: they stand there until they are sent or dropped.
private func leftWords(_ model: AppModel, _ stage: HoldStage, _ page: HomeState, at place: BarPlace, beside: Bool) -> String? {
    guard page.typing == nil, let target = page.aim, barPlace(model, stage, beside: beside, about: target) == place,
          let key = model.sayBox.address(target) else { return nil }
    let text = model.sayBox[key]
    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
}

/// Words said to a conversation that is not open, on the main page and in the list: the three seconds in which they can be taken
/// back, the box to change them in, and the one line about what just happened.
struct SpokenBar: View {
    let model: AppModel
    let place: BarPlace
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(Chrome.self) private var chrome
    @Environment(\.homeBeside) private var beside
    @State private var buttons = BarButtons()
    @State private var confirmation: (key: SayBox.Address, target: SayTarget, text: String)?

    var body: some View {
        let typed = stage.typed
        VStack(spacing: 0) {
            if let words = model.sayBox.words, barPlace(model, stage, beside: beside, about: words.target) == place {
                BarSay(model: model, words: words, editAtHome: { edit(words) })
            } else if page.typing == place, page.aim != nil {
                editor
            } else {
                lines
            }
        }
        .environment(buttons)
        .coordinateSpace(.named("black.bar"))
        .onChange(of: typed?.id, initial: true) { accept(typed) }
        .onChange(of: model.homePlace) { confirmation = nil }
        .alert(L("上一条可能已执行，仍要发送修改后的内容吗？"),
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { proposed in
            Button("取消", role: .cancel) {}
            Button("发送") {
                guard model.sayBox[proposed.key] == proposed.text,
                      model.sayBox.sendDraft(proposed.key, to: proposed.target, confirmed: true) else { return }
                page.aim = nil
                page.rest()
            }
        }
    }

    @ViewBuilder private var lines: some View {
        let notice = barPlace(model, stage, beside: beside, about: nil) == place && barLine(model, stage) != nil
        let draft = leftWords(model, stage, page, at: place, beside: beside)
        if notice || draft != nil {
            VStack(spacing: 6) {
                if notice {
                    BarLine(model: model) { EmptyView() }
                        .padding(.horizontal, 16).background(Look.black, in: Capsule())
                }
                if let draft, let target = page.aim {
                    Button(action: stage.tap { page.write(to: target, at: place) }) {
                        Label(draft, systemImage: "pencil").lineLimit(1)
                            .padding(.horizontal, 16).frame(minHeight: 44).glassEffect(.regular, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.bar.text")
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    private var editor: some View {
        let box = model.sayBox
        let key = page.aim.flatMap { box.address($0) }
        // Bind to this precise address so late keyboard writes cannot cross a recipient change.
        let draft = Binding<String>(get: { key.map { box[$0] } ?? "" }, set: { value in if let key { box[key] = value } })
        let aim = Binding<SayTarget?>(get: { page.aim }, set: { turn(to: $0) })
        return TypeBox(model: model, text: draft, aim: aim, send: { target, text in
            guard let key, key == box.address(target), box[key] == text else { return false }
            if box.needsConfirmation(key) {
                confirmation = (key, target, text)
                return false
            }
            return box.sendDraft(key, to: target)
        }, rest: { page.rest() }, close: {
            // After a send the aim is gone already, and an earlier draft may lie underneath.
            if page.aim != nil, let key {
                box.drop(key)
                page.aim = nil
            }
            page.rest()
        })
    }

    private func turn(to next: SayTarget?) {
        let box = model.sayBox
        guard let next, let old = page.aim, let key = box.address(old), key != box.address(next) else { page.aim = next; return }
        let words = box[key]
        box.drop(key)
        if case let .fresh(app, folder, projectless) = next, !model.workspace.busy {
            page.aim = nil
            page.rest()
            begin(app, folder, projectless, words)
        } else {
            box.append(words, to: next)
            page.aim = next
        }
    }

    /// A new conversation is written in its own panel, wherever it was asked for.
    private func begin(_ app: String, _ folder: String, _ projectless: Bool, _ text: String) {
        chrome.newFromBox = false
        chrome.newEntry = .write
        chrome.closeDrawer()
        model.startNew(app: app, folder: folder, projectless: projectless, text: text)
    }

    private func edit(_ words: SayBox.Words) {
        let box = model.sayBox
        // Keep the original request here for an unchanged retry or confirmation of an edit.
        if case let .fresh(app, folder, projectless) = words.target, !words.uncertain, !model.workspace.busy {
            guard box.words?.id == words.id, let taken = box.take() else { return }
            begin(app, folder, projectless, taken.text)
        } else if box.edit(words) {
            page.write(to: words.target, at: place)
        }
    }

    private func accept(_ typed: HeldWords?) {
        guard let typed, barPlace(model, stage, beside: beside, about: typed.target) == place else { return }
        guard let target = typed.target else {
            page.find = typed.text
            page.searching = true
            if !beside, !chrome.drawer { chrome.openDrawer() }
            stage.typed = nil
            return
        }
        // The open conversation takes these into its own box (PageLook.takeWords); the list only gets out of the way.
        if typed.goOn(model.openItem) {
            chrome.closeDrawer()
            return
        }
        stage.typed = nil
        if case let .fresh(app, folder, projectless) = target, !model.workspace.busy {
            begin(app, folder, projectless, typed.text)
        } else {
            model.sayBox.append(typed.text, to: target)
            page.write(to: target, at: place)
        }
    }
}
