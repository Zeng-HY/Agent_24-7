import Foundation
import TeleplyModel

extension AppModel {
    public var shownLayout: ConsoleLayout? { device?.id == layoutDevice ? layout : nil }

    func fetchLayout(_ device: Computer) async throws {
        let rows = listGroup == "mine"
        let reply = try await client.detail(device: device.id, route: "console/layout", query: rows ? [("rows", "1")] : [])
        guard !Task.isCancelled, self.device?.id == device.id else { return }
        if rows { layoutRows = parseLayoutRows(reply) }
        else if layoutDevice != device.id { layoutRows = [:] }
        layout = parseConsoleLayout(reply)
        layoutDevice = device.id
        layoutError = nil
        layoutReadAt = services.now()
    }

    func layoutFailure(_ error: any Error) -> String {
        if let failure = error as? ServiceFailure, failure.status == 404 || failure.detail == "没有这个接口" {
            return "电脑上的遥应版本太旧，更新电脑端后才能用分组"
        }
        return describe(error)
    }

    public func refreshLayout(force: Bool = false) {
        guard let device, !expired, !layoutBusy else { return }
        if !force, layoutDevice == device.id, services.now() - layoutReadAt < 30_000 { return }
        if !force, layoutReadingDevice == device.id { return }
        layoutRead?.cancel()
        layoutReadingDevice = device.id
        layoutRead = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { layoutReadingDevice = nil } }
            do { try await fetchLayout(device) }
            catch {
                if !Task.isCancelled, self.device?.id == device.id, shownLayout == nil { layoutError = layoutFailure(error) }
            }
        }
    }

    func layoutAction(_ body: JSONValue, done: String, after: (@MainActor (JSONValue) async throws -> Void)? = nil) {
        guard !layoutBusy, let device else { return }
        layoutBusy = true
        layoutReadingDevice = nil
        layoutRead?.cancel()
        layoutWrite = Task { [weak self] in
            guard let self else { return }
            defer { layoutBusy = false }
            if shownLayout == nil {
                do { try await fetchLayout(device) }
                catch {
                    if self.device?.id == device.id { notice = "没改成：" + layoutFailure(error) }
                    return
                }
            }
            guard self.device?.id == device.id else { return }
            do {
                let reply = try await client.detail(device: device.id, route: "console/layout", body: body)
                guard self.device?.id == device.id else { return }
                layout = parseConsoleLayout(reply)
                layoutDevice = device.id
                layoutReadAt = services.now()
                try await after?(reply)
                guard self.device?.id == device.id else { return }
                notice = done
                layoutBusy = false
                if listGroup == "mine" { refreshLayout(force: true) }
            } catch {
                if self.device?.id == device.id { notice = "没改成：" + describe(error) }
            }
        }
    }

    public func pin(_ chat: Chat) {
        guard !chat.group, chat.kind.isEmpty else { return }
        layoutAction(["action": "move_item", "key": .string(rowKey(chat)), "target_kind": "pinned", "meta": layoutMeta(chat)], done: "已置顶")
    }

    public func unpin(_ chat: Chat) {
        guard !chat.group, chat.kind.isEmpty else { return }
        layoutAction(["action": "unpin_item", "key": .string(rowKey(chat))], done: "已取消置顶")
    }

    private func moveBody(_ chat: Chat, _ id: String) -> JSONValue {
        ["action": "move_item", "key": .string(rowKey(chat)), "target_kind": "group", "target_id": .string(id), "meta": layoutMeta(chat)]
    }

    public func moveToGroup(_ chat: Chat, _ group: LayoutGroup) {
        guard !chat.group, chat.kind.isEmpty else { return }
        layoutAction(moveBody(chat, group.id), done: "已移到分组")
    }

    public func removeFromGroup(_ chat: Chat) {
        guard !chat.group, chat.kind.isEmpty else { return }
        layoutAction(["action": "move_item", "key": .string(rowKey(chat)), "target_kind": "ungrouped"], done: "已移出分组")
    }

    private func cleanName(_ name: String) -> String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }

    public func createGroup(_ name: String, moving: Chat? = nil) {
        let name = cleanName(name)
        guard !name.isEmpty, let device else { return }
        let body: JSONValue = ["action": "create_group", "name": .string(name)]
        guard let moving else { layoutAction(body, done: "已新建分组"); return }
        guard !moving.group, moving.kind.isEmpty else { return }
        layoutAction(body, done: "已移到分组") { reply in
            let id = reply["created_group_id"].string()
            guard !id.isEmpty else { throw RelayError.unreadable }
            let moved = try await self.client.detail(device: device.id, route: "console/layout", body: self.moveBody(moving, id))
            if self.device?.id == device.id { self.layout = parseConsoleLayout(moved) }
        }
    }

    public func renameGroup(_ group: LayoutGroup, to name: String) {
        let name = cleanName(name)
        guard !name.isEmpty else { return }
        layoutAction(["action": "rename_group", "group_id": .string(group.id), "name": .string(name)], done: "已改名")
    }

    public func deleteGroup(_ group: LayoutGroup) {
        layoutAction(["action": "delete_group", "group_id": .string(group.id)], done: "已删除分组")
    }

    public func pendingLayoutError() async -> String? {
        await layoutRead?.value
        return shownLayout == nil ? layoutError : nil
    }

    func settleLayout() async {
        await layoutWrite?.value
        await layoutRead?.value
    }
}
