import Foundation
import Observation
import TeleplyModel

/// Session-local snapshots. A slow assistant never holds up the other meters or the computer list.
@Observable @MainActor
public final class DirectoryQuota {
    public private(set) var values: [String: AgentUsage] = [:]
    public private(set) var failed: Set<String> = []
    @ObservationIgnored private var owner: ChatKey?
    @ObservationIgnored private var fetched: [String: Date] = [:]
    @ObservationIgnored private var reads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var live = false
    @ObservationIgnored private var didWarm = false

    func bind(_ model: AppModel, active: Bool) {
        let place = model.expired || model.account == nil ? nil : model.homePlace
        if place != owner || !active {
            for task in reads.values { task.cancel() }
            reads.removeAll()
            if place != owner {
                owner = place
                fetched.removeAll()
                values = [:]
                failed = []
                didWarm = false
            }
        }
        live = active
        if active, !didWarm, !model.fixture, place != nil, model.device?.connectable == true,
           let apps = model.knownApps, !apps.isEmpty {
            didWarm = true
            refresh(model, warm: true)
        }
    }

    public func refresh(_ model: AppModel, warm: Bool = false) {
        guard live, let key = owner, model.homePlace == key, !model.expired,
              model.device?.connectable == true else { return }
        let client = model.client
        let demo = model.fixture
        for app in model.knownApps ?? [] where model.showsUsage(app) {
            guard reads[app] == nil, Date().timeIntervalSince(fetched[app] ?? .distantPast) >=
                    (failed.contains(app) ? 15 : 60) else { continue }
            reads[app] = Task { [weak self] in
                if warm { try? await Task.sleep(for: .milliseconds(750)) }
                guard !Task.isCancelled else { return }
                var value: AgentUsage?
                do {
                    if demo {
                        let report = try await client.detail(device: key.device, route: "usage")
                        value = AgentUsage(id: app, json: report["agents"][app].isObject ? report["agents"][app] : report[app])
                    } else {
                        let raw = try await client.directoryUsage(device: key.device, agent: app)
                        value = AgentUsage(id: app, json: raw)
                    }
                } catch { /* Keep the last successful reading. */ }
                guard !Task.isCancelled, let self, self.owner == key else { return }
                self.reads[app] = nil
                self.fetched[app] = Date()
                if let value, value.available, !value.windows.isEmpty || !value.text.isEmpty {
                    self.values[app] = value
                    self.failed.remove(app)
                } else {
                    self.failed.insert(app)
                }
            }
        }
    }
}

