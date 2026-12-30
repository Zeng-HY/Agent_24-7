import SwiftUI
import TeleplyModel
import TeleplyState

/*
 * What the panel of a new conversation is built of besides its model, folder and permission lines. The page in the system's share sheet
 * (TeleplyShare) is built of the same parts, so none of them knows the app around it.
 */

extension EnvironmentValues {
    /// Plain colours instead of what shines through: the person asked the system for them.
    nonisolated var plainPaper: Bool { accessibilityReduceTransparency || colorSchemeContrast == .increased }
    /// How much of the panel's foot lies under the keyboard, where the panel reaches below it. The system's sheet sees to that itself.
    @Entry var panelKeyboard: CGFloat = 0
}

/// Behind the whole panel, the keyboard and every height it takes. The system's sheet owns the backdrop, the shadow and the corners.
struct NewPaper: View {
    static let color = Look.pair(0xFAFAF9, 0x22211F)
    /// How far its rows stand from its edge, and how much further in the words of the message do.
    static let side: CGFloat = 20
    static let indent: CGFloat = 4

    /// How many lines of the message are in sight in a box [tall] high, one line being [line] high and six points between two of them.
    static func lines(in tall: CGFloat, of line: CGFloat) -> CGFloat { (tall + 6) / (line + 6) }

    /// With four lines and files the last row reached to the button that sends, although nothing was left between the rows (12-30). Then the
    /// rows of the model and of the permission begin a little inside the ones above them: they are taller than what is seen of them.
    static func squeeze(_ tight: Bool) -> CGFloat { tight ? -4 : 0 }

    @Environment(\.plainPaper) private var plain
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if plain {
            Color(uiColor: .systemBackground)
        } else {
            Rectangle().fill(.thinMaterial)
                .overlay {
                    LinearGradient(colors: [
                        Self.color.opacity(scheme == .dark ? 0.64 : 0.52),
                        Self.color.opacity(scheme == .dark ? 0.79 : 0.70)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
    }
}

/// The assistants as their marks, the chosen one with its name.
struct NewSourceRow: View {
    let apps: [String]
    let app: String
    let catalog: AgentCatalogSnapshot
    let choose: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.plainPaper) private var plain
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            ForEach(apps, id: \.self) { source in
                let selected = app == source
                let title = Labels.sourceName(source, catalog: catalog)
                Button {
                    // The press fades out; what is not its own changes from one frame to the next.
                    if !selected { withTransaction(Transaction(animation: nil)) { choose(source) } }
                } label: {
                    HStack(spacing: 6) {
                        SourceMark(app: source, size: 19, color: selected ? .primary : .secondary)
                        if selected && (!typeSize.isAccessibilitySize || apps.count == 1) {
                            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, selected ? 10 : 0)
                    .frame(minWidth: 44, maxWidth: selected && apps.count > 1 ? nil : .infinity, minHeight: 44)
                    .background {
                        if selected {
                            Capsule().fill(Look.pair(0xFFFFFF, 0x504F4B))
                                .padding(.vertical, 2)
                                .shadow(color: .black.opacity(plain ? 0 : 0.11), radius: 5, y: 2)
                                .matchedGeometryEffect(id: "source", in: selection)
                        }
                    }
                    .contentShape(Capsule())
                }
                .layoutPriority(selected ? 1 : 0)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("new.source.\(source)")
            }
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 1)
        .background {
            Capsule().fill(plain ? Color(uiColor: .secondarySystemFill) : Color.primary.opacity(scheme == .dark ? 0.09 : 0.06))
        }
        .animation(reduced ? nil : Gilt.motion, value: app)
    }
}

/// What stands in the way, what the computer did not say, and choices that do not go together.
struct NewDraftNotices: View {
    let workspace: WorkspaceModel
    let error: String?
    /// The draft shown is there; before that there is nothing to say about its choices.
    let ready: Bool

    var body: some View {
        if let error {
            Text(verbatim: said(error)).font(.footnote).foregroundStyle(.red)
        }
        if let note = workspace.newNote {
            Button { workspace.panel("new") } label: {
                Label(L(note), systemImage: "arrow.clockwise")
            }.font(.footnote).foregroundStyle(.secondary)
        }
        if ready, !workspace.newOptionsPending, let issue = workspace.newOptions.issue {
            Button { workspace.resetNewChoices() } label: {
                Label(issue + " · " + Labels.pick("重置首发设置", english: "Reset choices"), systemImage: "arrow.uturn.backward")
            }.font(.footnote).foregroundStyle(.red)
        }
    }
}

/// The foot of the panel: 先出计划, 电脑后台 and 编辑步骤 at the left, sending at the right.
struct NewFoot: View {
    enum Sending { case open, busy, done }

    let workspace: WorkspaceModel
    /// The draft can be changed now.
    let available: Bool
    /// It may go out.
    let can: Bool
    let sending: Sending
    /// Nil: there is no 编辑步骤 here.
    var steps: (() -> Void)?
    let send: () -> Void

    @Environment(\.plainPaper) private var plain

    var body: some View {
        let options = workspace.newOptions
        let modes = options.mode == "goal" ? [] : ["plan", "managed"].filter(options.offers)
        HStack(spacing: 8) {
            if !modes.isEmpty || steps != nil {
                HStack(spacing: 1) {
                    ForEach(modes, id: \.self) { mode in
                        modeButton(mode, active: options.mode == mode)
                    }
                    if let steps {
                        Button(action: steps) {
                            Image(systemName: "list.bullet.indent").frame(width: 44, height: 44).contentShape(Circle())
                        }
                        .disabled(!available)
                        .accessibilityLabel(Text(Labels.pick("编辑步骤", english: "Edit steps")))
                        .accessibilityIdentifier("new.plan")
                    }
                }
                .buttonStyle(.plain)
                // The discs keep their size, so the marks in them may not grow for ever.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(3)
                .background {
                    if plain {
                        Capsule().fill(Color(uiColor: .secondarySystemBackground))
                    } else {
                        Color.clear.glassEffect(.regular, in: .capsule)
                    }
                }
                .shadow(color: .black.opacity(plain ? 0 : 0.07), radius: 8, y: 3)
            }
            Spacer(minLength: 0)
            Button(action: send) {
                Image(systemName: sending == .done ? "checkmark" : "arrow.up").opacity(sending == .busy ? 0 : 1)
                    .overlay { if sending == .busy { ProgressView() } }
                    .animation(nil, value: sending)
            }
            .buttonStyle(NewSendStyle(gold: can || sending == .done))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!can)
            .accessibilityLabel(Text(L(sending == .done ? "完成" : "创建并发送")))
            .accessibilityValue(Text(L(sending == .busy ? "提交中" : "")))
            .accessibilityIdentifier("new.send")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            if plain {
                Color(uiColor: .systemBackground)
            } else {
                LinearGradient(colors: [NewPaper.color.opacity(0.36), NewPaper.color.opacity(0.88)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func modeButton(_ mode: String, active: Bool) -> some View {
        Button { workspace.toggleNewMode(mode) } label: {
            Image(systemName: mode == "plan" ? "checklist" : "desktopcomputer")
                .foregroundStyle(active ? Color.black : Color.primary)
                .frame(width: 44, height: 44)
                .background { if active { Circle().fill(Gilt.gold).padding(1) } }
                .contentShape(Circle())
        }
        .accessibilityLabel(Text(verbatim: mode == "plan" ? Labels.pick("先出计划", english: "Plan first")
                                 : Labels.pick("电脑后台", english: "Run in background")))
        .disabled(!available)
        .accessibilityIdentifier("new.mode.\(mode)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// [gold]: it can be pressed, or has just done its work.
struct NewSendStyle: ButtonStyle {
    let gold: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(gold ? Gilt.gold : Look.pair(0x777777, 0xB8B8B8))
            .frame(width: 54, height: 54)
            .background(gold ? Color.black : Look.pair(0xE5E5E5, 0x484848), in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

#if DEBUG
#Preview("New conversation · Send") {
    VStack {
        ForEach([ColorScheme.light, .dark], id: \.self) { appearance in
            HStack(spacing: 16) {
                ForEach([false, true], id: \.self) { gold in
                    Button {} label: { Image(systemName: "arrow.up") }
                        .buttonStyle(NewSendStyle(gold: gold))
                }
            }
            .padding()
            .background(NewPaper.color)
            .environment(\.colorScheme, appearance)
        }
    }
}
#endif
