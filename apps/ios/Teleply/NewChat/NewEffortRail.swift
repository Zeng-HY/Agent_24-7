import SwiftUI
import TeleplyState

/// The gold bar of a new conversation. The main page and the panel show the same draft through it, so they can never differ.
struct NewEffortRail: View {
    let workspace: WorkspaceModel
    /// What it shows; the main page may still have the one from before the last conversation.
    let pick: NewPick
    var pull: GoldPull? = nil
    /// The stop under the finger, for the word beside the model.
    @Binding var tracking: Int?

    var body: some View {
        let at = tracking.flatMap { pick.names.indices.contains($0) ? $0 : nil } ?? pick.selected
        ChampagneRail(label: L("推理强度"), names: pick.names, selected: pick.selected, peak: max(0, pick.levels - 1),
                      fast: pick.fast, goal: pick.goal(at: at), pull: pull, preview: { tracking = $0 }) { index in
            workspace.pickNewLevel(index)
        }
        .id(pick.rail)
        .disabled(workspace.busy || !workspace.ready || workspace.key?.chat != "@new" || workspace.key?.app != pick.app)
    }
}
