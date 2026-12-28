import Foundation
import TeleplyModel

public func renameTitle(_ text: String) -> String? {
    let name = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return (1...80).contains(name.count) ? name : nil
}

extension AppModel {
    public func renameChat(_ chat: Chat, title: String) {
        guard let device, !chat.group, chat.kind.isEmpty, catalog.can(chat.app, { $0.rename }) else { return }
        guard let name = renameTitle(title) else {
            notice = "名字要 1 到 80 个字"
            return
        }
        let client = client
        Task { [weak self] in
            do {
                _ = try await client.detail(device: device.id, route: "chat/rename", body: [
                    "app": .string(chat.app), "id": .string(chat.id), "title": .string(name),
                ])
                guard let self, self.device?.id == device.id else { return }
                self.notice = "已改名"
                self.loadTree(force: true)
                self.refreshListAfterActivity()
            } catch {
                guard let self, self.device?.id == device.id else { return }
                self.notice = "没改名：" + describe(error)
            }
        }
    }
}
