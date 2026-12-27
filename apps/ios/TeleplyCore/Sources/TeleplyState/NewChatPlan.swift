import Foundation
import Observation
import TeleplyModel

/// Local suggestions only. The goal and attachments stay in the ordinary @new draft.
@Observable
public final class NewChatPlan {
    public struct Step: Identifiable, Hashable, Sendable {
        public let id = UUID()
        public var title: String
        /// nil follows the lead chosen in the new conversation sheet.
        public var assistant: String?

        public init(_ title: String = "", assistant: String? = nil) {
            self.title = title
            self.assistant = assistant
        }
    }

    public private(set) var steps: [Step] = []
    public private(set) var reviewing: ChatKey?

    func open(_ key: ChatKey) {
        guard key.chat == "@new" else { return }
        if steps.isEmpty {
            steps = [
                Step(Labels.pick("明确需求和交付标准", english: "Clarify the requirements and deliverables")),
                Step(Labels.pick("按要求执行", english: "Carry out the work")),
                Step(Labels.pick("检查并交付成果", english: "Check and deliver the results"))
            ]
        }
        reviewing = key
    }

    public func cancel() { reviewing = nil }

    func reset() {
        cancel()
        steps = []
    }

    /// Position is zero-based in the finished list, including a newly inserted step.
    public func save(_ step: Step, at position: Int) {
        let title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reviewing != nil, !title.isEmpty else { return }
        var edited = step
        edited.title = title
        steps.removeAll { $0.id == step.id }
        steps.insert(edited, at: min(max(0, position), steps.count))
    }

    public func remove(_ step: Step) {
        guard reviewing != nil, steps.count > 1 else { return }
        steps.removeAll { $0.id == step.id }
    }

    func message(goal: String, lead: String, apps: [String], catalog: AgentCatalogSnapshot) -> String? {
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !steps.isEmpty, apps.contains(lead), catalog.caps(lead).new else { return nil }
        let name = catalog.name(lead)
        let heading = Labels.pick("分工建议（主助手 \(name)，未经另行确认请勿外派）", english: "Suggested roles (lead: \(name)). Do not delegate without separate confirmation.")
        var lines = [goal, "", heading]
        for (index, step) in steps.enumerated() {
            let app = step.assistant ?? lead
            guard apps.contains(app), catalog.caps(app).new else { return nil }
            lines.append("\(index + 1). [\(catalog.name(app))] \(step.title)")
        }
        return lines.joined(separator: "\n")
    }
}

extension WorkspaceModel {
    /// The bar may request review just after startNew binds the key, before its draft has loaded.
    public func reviewPlan() {
        guard let key, !busy else { return }
        newPlan.open(key)
    }

    public func confirmPlan(for owner: ChatKey, apps: [String]) {
        guard key == owner, newPlan.reviewing == owner, pane == "new", ready, !busy,
              let message = newPlan.message(goal: saved["first_message"].string(), lead: owner.app,
                                            apps: apps, catalog: catalog) else { return }
        create(plannedMessage: message)
    }
}
