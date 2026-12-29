import SwiftUI
import TeleplyModel
import TeleplyState

extension EnvironmentValues {
    @Entry var slideInsets: EdgeInsets = EdgeInsets()
}

extension View {
    /// Expand the layer *before* applying rounded clipping. The inverse padding keeps the
    /// original proposal for the navigation stack, scroll views and safe-area controls.
    func slideSurface(_ insets: EdgeInsets, radius: CGFloat, fill: Color) -> some View {
        self.padding(insets)
            .background(fill, ignoresSafeAreaEdges: [])
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                bottom: -insets.bottom, trailing: -insets.trailing))
    }
}

struct DirectoryHost<Content: View>: View {
    let model: AppModel
    let inset: CGFloat
    @ViewBuilder let content: Content
    @Environment(Chrome.self) private var chrome
    @Environment(HomeState.self) private var page
    @Environment(HoldStage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.slideInsets) private var edges
    @State private var travel: CGFloat?
    @State private var once = false

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, min(proxy.size.width - 64, 390))
            let rest = chrome.drawer ? width : 0
            let x = still ? rest : travel ?? rest
            ZStack(alignment: .leading) {
                LeftList(model: model, inset: inset)
                    .environment(\.homeAnimating, chrome.drawer)
                    .frame(width: width)
                    .allowsHitTesting(chrome.drawer && travel == nil)
                    .accessibilityHidden(ListTry.way == 4 ? once && !chrome.drawer : !chrome.drawer)
                    .task {
                        guard ListTry.on else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        once = true
                        try? await Task.sleep(for: .seconds(2.5))
                        ListTry.look("start")
                    }
                    .task(id: chrome.drawer) {
                        guard ListTry.on, once else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        ListTry.look("list open \(chrome.drawer)")
                    }
                content
                    .allowsHitTesting(!chrome.drawer)
                    .accessibilityHidden(chrome.drawer)
                    .overlay {
                        if chrome.drawer {
                            HomeInk.paper.opacity(0.55).ignoresSafeArea()
                                .contentShape(Rectangle())
                                .onTapGesture { chrome.closeDrawer() }
                                .accessibilityHidden(true)
                        }
                    }
                    .slideSurface(edges, radius: 46 * x / width, fill: HomeInk.paper)
                    .offset(x: x)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .slideSurface(edges, radius: 0, fill: HomeInk.under)
            .background(HomeInk.under.ignoresSafeArea(.container))
            .animation(still || travel != nil ? nil : Gilt.motion, value: chrome.drawer)
            .gesture(SidePan(stage: stage, begins: { velocity in
                guard !voiceOver, model.workspace.pane == nil, page.quick != .settings,
                      !stage.dictating, !chrome.conversationDetails else { return false }
                if chrome.drawer { return velocity < 0 }
                // The conversation owns a leftward drag, the gold bar any that begins on it.
                return velocity > 0 && page.typing == nil && !chrome.pull.touched
            }, change: { dx in
                page.sliding = true
                travel = min(width, max(0, rest + dx))
            }, finish: { dx, speed, cancelled in
                let keep = chrome.drawer ? dx > -width * 0.4 : dx > width * 0.4
                let open = cancelled ? chrome.drawer : abs(speed) > 550 ? speed > 0 : keep
                withAnimation(still ? nil : Gilt.motion, completionCriteria: .removed) {
                    travel = nil
                    if open != chrome.drawer {
                        if open { chrome.openDrawer() } else { chrome.closeDrawer() }
                    }
                } completion: {
                    if travel == nil { page.sliding = false }
                }
            }))
            .onChange(of: chrome.drawer, initial: true) { _, open in
                stage.covered = open
                page.rest()
                // Not when it opens: a search may have opened it.
                if open { dismissHomeKeyboard() } else { page.resetList() }
            }
            .onChange(of: proxy.size.width) { travel = nil; page.sliding = false }
            .onChange(of: model.homePlace) { travel = nil; page.sliding = false }
            // Not when a first message's page becomes its conversation behind it: nobody chose another one.
            .onChange(of: model.conversation.key) { old, next in
                if chrome.drawer, !model.grew(from: old, to: next) { chrome.closeDrawer() }
            }
            .onAppear {
                // The page that was chosen is there at once: only the list itself is seen to go. Two motions, the page's own under the
                // list's, left a strip of the page before between them (12-30).
                model.turnPage = { [chrome] change in
                    guard chrome.overPage else { return change() }
                    var quiet = Transaction()
                    quiet.disablesAnimations = true
                    withTransaction(quiet, change)
                }
            }
            .onDisappear {
                travel = nil
                page.sliding = false
                stage.covered = false
                chrome.closeDrawer()
                model.turnPage = { $0() }
            }
        }
    }
}

/// The paper meets the content surface at its trailing edge. Only the fill extends
/// above and below the row, leaving the ScrollView and button hit testing unchanged.
nonisolated struct DirectorySelection: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.height / 2, rect.width / 2)
        let join = min(CGFloat(14), rect.width / 2)
        let left = rect.minX, right = rect.maxX
        let top = rect.minY, bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: right, y: top - join))
        path.addArc(tangent1End: CGPoint(x: right, y: top),
                    tangent2End: CGPoint(x: right - join, y: top), radius: join)
        path.addLine(to: CGPoint(x: left + r, y: top))
        path.addArc(tangent1End: CGPoint(x: left, y: top),
                    tangent2End: CGPoint(x: left, y: top + r), radius: r)
        path.addArc(tangent1End: CGPoint(x: left, y: bottom),
                    tangent2End: CGPoint(x: left + r, y: bottom), radius: r)
        path.addLine(to: CGPoint(x: right - join, y: bottom))
        path.addArc(tangent1End: CGPoint(x: right, y: bottom),
                    tangent2End: CGPoint(x: right, y: bottom + join), radius: join)
        path.closeSubpath()
        return path
    }
}

extension View {
    func directorySelection(_ selected: Bool) -> some View {
        background {
            if selected {
                DirectorySelection().fill(HomeInk.paper).allowsHitTesting(false)
            }
        }
    }
}
