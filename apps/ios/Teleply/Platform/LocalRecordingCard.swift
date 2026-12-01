@preconcurrency import ActivityKit
import Foundation
import TeleplyIsland
import TeleplyState

@MainActor final class LocalRecordingCard: RecordingCard {
    private var activity: Activity<IslandAttributes>?

    func start(_ identity: IslandIdentity, _ state: IslandState) throws {
        var attributes = IslandAttributes(identity)
        attributes.recording = true
        activity = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil),
                                        pushType: nil)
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
