import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState

@MainActor
struct ConsoleLayoutTests {
    private func row(_ id: String, app: String = "codex", status: String = "idle", updated: Int64 = 0) -> Chat {
        var chat = Chat(id: id, title: id)
        chat.app = app
        chat.status = status
        chat.updated = updated
        return chat
    }

    private func sections(_ chats: [Chat], _ layout: ConsoleLayout, rows: [String: Chat] = [:],
                          source: String = "all", status: String = "all", more: Bool = false) -> [MineSection] {
        mineSections(chats: chats, layout: layout, rows: rows, hidden: [], source: source, status: status, more: more)
    }

    @Test func parseSortAndChainDefaults() {
        let layout = parseConsoleLayout(["pinned": ["codex:a"], "pinned_sort": "updated",
            "groups": [["id": "g", "name": "a", "sort": "updated", "items": ["claude:b"]], ["id": "h", "sort": "x"]],
            "chains": [["keys": ["codex:a", "claude:b"], "latest": "claude:b"]]])
        #expect(layout.pinned == ["codex:a"])
        #expect(layout.pinnedSort == "updated")
        #expect(layout.groups == [LayoutGroup(id: "g", name: "a", items: ["claude:b"], sort: "updated"),
                                  LayoutGroup(id: "h", name: "", items: [], sort: "manual")])
        #expect(layout.chainLatest == ["codex:a": "claude:b", "claude:b": "claude:b"])
        #expect(parseConsoleLayout([:]).chainLatest.isEmpty)
    }

    @Test func pinnedGroupedAndRemainingKeepOrderAndSkipMissingKeys() {
        var layout = ConsoleLayout()
        layout.pinned = ["codex:a"]
        layout.groups = [LayoutGroup(id: "g", name: "g", items: ["codex:b", "codex:x"])]
        let page = [row("a"), row("b"), row("c"), row("d")]
        let result = sections(page, layout)
        #expect(result.map(\.id) == ["__pinned__", "g", "__other__"])
        #expect(result.map { $0.rows.map(\.id) } == [["a"], ["b"], ["c", "d"]])
        layout.chainLatest = ["codex:c": "codex:b", "codex:b": "codex:b"]
        #expect(sections(page, layout).last?.rows.map(\.id) == ["d"])
        layout.chainLatest["codex:c"] = "codex:d"
        #expect(sections(page, layout).last?.rows.map(\.id) == ["c", "d"])
    }

    @Test func supplementalRowsFillGapsAndHonorSourceAndStatus() {
        let rows = parseLayoutRows(["rows": ["claude:y": ["id": "y", "app": "claude"], "invalid": [:]]])
        #expect(rows.count == 1)
        var layout = ConsoleLayout()
        layout.groups = [LayoutGroup(id: "g", name: "g", items: ["claude:y"])]
        layout.pinned = ["codex:a"]
        let page = [row("a", status: "running")]
        #expect(sections(page, layout, rows: rows)[1].rows.map(\.id) == ["y"])
        let filtered = sections(page + [row("y", app: "claude")], layout, rows: rows, source: "codex", status: "idle")
        #expect(filtered.map(\.id) == ["g"])
        #expect(filtered[0].rows.isEmpty)
        #expect(sections(page, layout, rows: rows, source: "codex")[1].rows.isEmpty)
    }

    @Test func updatedSortChangesManualOrder() {
        let page = [row("a", updated: 1), row("b", updated: 2)]
        for sort in ["manual", "updated"] {
            var layout = ConsoleLayout()
            layout.groups = [LayoutGroup(id: "g", name: "g", items: page.map(rowKey), sort: sort)]
            let ids = sections(page, layout)[0].rows.map(\.id)
            #expect(ids == (sort == "manual" ? ["a", "b"] : ["b", "a"]))
        }
    }

    @Test func emptyGroupFoldsAndNewGroupPrecedesPagination() {
        var layout = ConsoleLayout()
        layout.groups = [LayoutGroup(id: "g", name: "g", items: [])]
        #expect(sections([], layout).map(\.id) == ["g"])
        let result = sections([], layout, more: true)
        #expect(result.map(\.id) == ["g", "__other__"])
        let open = mineListItems(result, folded: [], expanded: [], more: [:])
        #expect(open.map(\.id) == ["section:g", "empty:g", "new-group", "section:__other__"])
        if case .emptyGroup(let id) = open[1].kind { #expect(id == "g") }
        else { Issue.record("Expected empty group hint") }
        #expect(mineListItems(result, folded: ["g"], expanded: [], more: [:]).map(\.id) == ["section:g", "new-group", "section:__other__"])
    }

    @Test func savedGroupModeDefaultsToMine() {
        let defaults = UserDefaults(suiteName: "layout-" + UUID().uuidString)!
        #expect(validListGroup("project") == "project")
        #expect(validListGroup("x") == "mine")
        #expect(makeApp(groupingDefaults: defaults).listGroup == "mine")
        defaults.set("app", forKey: "teleply.listGroup")
        #expect(makeApp(groupingDefaults: defaults).listGroup == "app")
        defaults.set("x", forKey: "teleply.listGroup")
        #expect(makeApp(groupingDefaults: defaults).listGroup == "mine")
    }

    @Test func demoPinThenCreateAndMoveThenDeleteMissingGroup() async throws {
        let model = makeApp(groupingDefaults: UserDefaults(suiteName: "layout-" + UUID().uuidString)!)
        model.openDemo()
        model.login(name: "x", password: "y")
        await model.settle()
        model.select(model.account!.devices[0])
        await model.settle()
        model.refreshLayout(force: true)
        await model.settleLayout()
        #expect(model.shownLayout?.pinned.count == 1)
        let key = try #require(model.shownLayout?.groups.first { $0.id == "grp_demo" }?.items.first)
        let chat = try #require(model.layoutRows[key])
        model.pin(chat)
        await model.settleLayout()
        #expect(model.notice == "已置顶")
        #expect(model.shownLayout?.isPinned(key) == true)
        #expect(model.shownLayout?.groupOf(key) == nil)
        model.createGroup("新组", moving: chat)
        await model.settleLayout()
        #expect(model.notice == "已移到分组")
        #expect(model.shownLayout?.groups.first?.name == "新组")
        #expect(model.shownLayout?.groups.first?.items == [key])
        model.deleteGroup(LayoutGroup(id: "missing", name: "a", items: []))
        await model.settleLayout()
        #expect(model.notice == "没改成：找不到这个分组")
    }
}
