@preconcurrency import ActivityKit
import Foundation
import TeleplyIsland
import TeleplyState

@MainActor final class LocalRecordingCard: RecordingCard {
    private var activity: Activity<IslandAttributes>?

    func start(_ identity: IslandIdentity, _ state: IslandState) throws {
        var attributes = IslandAttributes(identity)
        attributes.recording = true
        let fresh = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil),
                                         pushType: nil)
        activity = fresh
        // A card from a recording the app never closed (quit half-way) would sit next to this one on the lock screen.
        let keep = fresh.id
        Task {
            for old in Activity<IslandAttributes>.activities where old.attributes.recording == true && old.id != keep {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    func update(_ state: IslandState, alert: Bool) async {
        guard let activity else { return }
        let notice = alert ? AlertConfiguration(title: "\(activity.attributes.title)",
            body: "\(state.askText ?? "")", sound: .default) : nil
        await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: notice)
    }

    func close() async {
        let owned = activity
        activity = nil
        await owned?.end(nil, dismissalPolicy: .immediate)
    }
}
