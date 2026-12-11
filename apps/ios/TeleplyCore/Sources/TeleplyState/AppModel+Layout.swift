import Foundation
import TeleplyModel

extension AppModel {
    static let consoleFoldsKey = "teleply.console.folds"

    func resetConsoleLayout() {
        consoleLayoutTask?.cancel()
        consoleLayoutMutateTask?.cancel()
        consoleLayoutTask = nil
        consoleLayoutMutateTask = nil
        consoleLayout = nil
        consoleLayoutDevice = ""
        consoleLayoutAskedDevice = ""
        consoleLayoutSerial += 1
        consoleLayoutApplied = consoleLayoutSerial
    }

    public func visibleConsoleSections(query overrideQuery: String? = nil) -> [ConsoleSection] {
        TeleplyModel.visibleConsoleSections(layout: consoleLayout, query: overrideQuery ?? query, status: listStatus, source: listSource)
    }

    public func isChatPinned(_ chat: Chat) -> Bool { consoleLayout?.pinned.contains(rowKey(chat)) == true }

    public func isConsoleSectionCollapsed(_ section: ConsoleSection) -> Bool {
        guard let device else { return section.defaultCollapsed }
        return consoleGroupCollapsed[device.id + ":" + section.id] ?? section.defaultCollapsed
    }

    public func toggleConsoleSection(_ section: ConsoleSection) {
        guard let device else { return }
        consoleGroupCollapsed[device.id + ":" + section.id] = !isConsoleSectionCollapsed(section)
        if !fixture { groupingDefaults.set(consoleGroupCollapsed, forKey: Self.consoleFoldsKey) }
    }

    func loadConsoleLayout(device id: String) async {
        guard device?.id == id else { return }
        consoleLayoutAskedDevice = id
        consoleLayoutSerial += 1
        let serial = consoleLayoutSerial
        guard let reply = try? await client.consoleLayout(device: id),
              !Task.isCancelled, device?.id == id, serial > consoleLayoutApplied else { return }
        consoleLayoutApplied = serial
        if let layout = parseConsoleLayout(reply) {
            consoleLayout = layout
            consoleLayoutDevice = id
        }
    }

    func refreshConsoleLayout(device id: String) {
        consoleLayoutTask?.cancel()
        consoleLayoutTask = Task { [weak self] in await self?.loadConsoleLayout(device: id) }
    }

    public func pinChat(_ chat: Chat) {
        guard !chat.group, chat.kind.isEmpty, !chat.app.isEmpty, !chat.id.isEmpty else { return }
        mutateConsoleLayout(consolePinRequestBody(chat: chat), success: "已置顶", failure: "没置顶成功，请再试一次")
    }

    public func unpinChat(_ chat: Chat) { unpinChat(key: rowKey(chat)) }

    public func unpinChat(key: String) {
        mutateConsoleLayout(consoleUnpinRequestBody(key: key), success: "已取消置顶", failure: "没取消置顶成功，请再试一次")
    }

    private func mutateConsoleLayout(_ body: JSONValue, success: String, failure: String) {
        guard let id = device?.id else { return }
        let previous = consoleLayoutMutateTask
        consoleLayoutMutateTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, device?.id == id else { return }
            do {
                let reply = try await client.mutateConsoleLayout(device: id, body: body)
                guard !Task.isCancelled, device?.id == id else { return }
                if let layout = parseConsoleLayout(reply) {
                    consoleLayoutSerial += 1
                    consoleLayoutApplied = consoleLayoutSerial
                    consoleLayoutDevice = id
                    consoleLayout = layout
                    layoutRevision = layout.revision
                } else {
                    await loadConsoleLayout(device: id)
                    guard !Task.isCancelled, device?.id == id else { return }
                    layoutRevision = consoleLayout?.revision
                }
                notice = success
            } catch {
                guard !Task.isCancelled, device?.id == id else { return }
                let detail = (error as? ServiceFailure)?.detail.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                notice = detail.isEmpty ? failure : detail
            }
        }
    }
}
