import Foundation
import Testing
import TeleplyModel
@testable import TeleplyDemo
@testable import TeleplyState

struct DelegationTests {
    @Test func nestedFieldsRequireAnExplicitBoolean() throws {
        let root = try parseChat(["id": "root", "children": [
            ["id": "child", "parent_app": "codex", "delegated_from": ["title": "主对话"], "children": [
                ["id": "yes", "readable": true], ["id": "no", "readable": false],
                ["id": "string", "readable": "true"], ["id": "number", "readable": 1]
            ]]
        ]])
        let child = try #require(root.children.first)
        #expect(child.readable == nil)
        #expect(child.parentApp == "codex")
        #expect(child.delegatedFromTitle == "主对话")
        #expect(child.children.map(\.readable) == [true, false, nil, nil])
    }

    @Test func destinationsRespectAssistantAndImmediateParent() throws {
        let parent = try parseChat(["id": "parent", "app": "deepseek"])
        var child = try parseChat(["id": "child", "app": "deepseek", "kind": "delegated", "parent": "parent"])
        #expect(childDestination(child, parent: parent) == child)
        child.kind = "subagent"
        child.readable = true
        #expect(childDestination(child, parent: parent) == child)
        child.readable = false
        #expect(childDestination(child, parent: parent) == parent)
        var wrong = parent
        wrong.app = "codex"
        child.parentTitle = "真正的父对话"
        let destination = childDestination(child, parent: wrong)
        #expect(destination.id == "parent" && destination.app == "deepseek" && destination.title == child.parentTitle)
        child.parent = ""
        #expect(childDestination(child, parent: parent) == parent)
    }

    @Test func indentStopsAtThreeWhileDeeperRowsStillExpand() {
        var root = Chat(id: "4", title: "leaf")
        var expanded = Set<String>()
        for index in (0...3).reversed() {
            var parent = Chat(id: String(index), title: "parent")
            parent.children = [root]
            parent.childCount = index == 2 ? 2 : 1
            expanded.insert(rowKey(parent))
            root = parent
        }
        let rows = childListItems(root, expanded: expanded, more: [:])
        let depths = rows.compactMap { row -> Int? in
            if case .child(_, _, let depth) = row.kind { return depth }
            return nil
        }
        #expect(depths == [1, 2, 3, 3])
        let moreDepths = rows.compactMap { row -> Int? in
            if case .more(_, 1, let depth) = row.kind { return depth }
            return nil
        }
        #expect(moreDepths == [3])
    }

    @MainActor @Test func groupedPollRemovesFormerTopLevelChildAndKeepsLaterPage() async throws {
        let suite = "delegation-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "teleply.groupDelegated")

        let world = DemoWorld()
        let device = DemoData.computerA
        world.state.withLock { _ = $0.unlinkedDevices.insert(device) }
        let model = makeApp(world: world, groupingDefaults: defaults)
        await AppModelTests().signedInOnA(model)
        model.moreChats()
        await model.settle()
        let child = try #require(model.chats.first { $0.id == "deepseek-demo" })
        let older = try #require(model.chats.first { $0.id == "older" })

        world.state.withLock { _ = $0.unlinkedDevices.remove(device) }
        try await model.mergeFirstPage()

        let parent = try #require(model.chats.first { $0.id == "demo" })
        #expect(parent.children.contains { rowKey($0) == rowKey(child) })
        #expect(!model.chats.contains { rowKey($0) == rowKey(child) })
        #expect(model.chats.contains(older))
    }

    @MainActor @Test func preferenceSettingsAndUnlinkRoundTrip() async throws {
        let suite = "delegation-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let world = DemoWorld()
        let model = makeApp(world: world, groupingDefaults: defaults)
        await AppModelTests().signedInOnA(model)
        #expect(!model.groupDelegated)
        await model.loadDelegationSettings()
        #expect(model.delegationInfer == false)
        await model.setDelegationInfer(true)
        await model.loadDelegationSettings()
        #expect(model.delegationInfer == true && !model.delegationInferBusy)
        world.network = .offline
        await model.setDelegationInfer(false)
        #expect(model.delegationInfer == true && model.delegationError != nil)
        world.network = .instant
        model.setGroupDelegated(true)
        await model.settle()
        #expect(makeApp(groupingDefaults: defaults).groupDelegated)
        let parent = try #require(model.chats.first { $0.id == "demo" })
        let child = try #require(parent.children.first)
        #expect(child.kind == "delegated" && child.app == "deepseek")
        #expect(!model.chats.contains { $0.id == child.id })
        model.moreChildren(parent)
        for _ in 0..<100 where model.moreKids[rowKey(parent)] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let native = try #require(model.moreKids[rowKey(parent)]?.first)
        #expect(native.readable == true && native.parent == parent.id)
        model.listDisplay(source: "deepseek")
        await model.settle()
        #expect(model.chats.first { $0.id == child.id }?.delegatedFromTitle == parent.title)
        model.listDisplay(source: "all")
        await model.settle()
        model.unlinkDelegated(child)
        await model.settle()
        #expect(model.notice == "已移出到顶层列表")
        #expect(model.chats.contains { $0.id == child.id })
        model.moreKids[rowKey(parent)] = [child]
        model.setGroupDelegated(false)
        #expect(model.moreKids.isEmpty)
        await model.settle()
        #expect(!makeApp(groupingDefaults: defaults).groupDelegated)
    }
}
