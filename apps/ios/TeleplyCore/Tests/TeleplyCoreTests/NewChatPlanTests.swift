import Foundation
import Testing
import TeleplyModel
@testable import TeleplyState

@MainActor
struct NewChatPlanTests {
    @Test func editsAreLocalAndFollowTheStepWhenMoved() throws {
        let plan = NewChatPlan()
        let key = ChatKey(scope: "account", device: "one", app: "codex", chat: "@new")
        plan.open(key)
        let first = try #require(plan.steps.first)
        let last = try #require(plan.steps.last)
        var edited = first
        edited.title = "  核对数量  "
        edited.assistant = "claude"
        plan.save(edited, at: 2)
        plan.remove(last)
        plan.remove(plan.steps[0])
        plan.remove(edited)
        plan.save(.init("   "), at: 0)
        #expect(plan.steps.count == 1)
        #expect(plan.steps.first?.id == first.id)
        plan.save(.init("整理材料"), at: 0)
        plan.cancel()
        plan.open(key)
        let apps = ["claude", "codex"]
        let goal = "保留原文\n第二行"
        let message = try #require(plan.message(goal: goal, lead: "codex", apps: apps, catalog: .builtin))
        #expect(message.hasPrefix(goal + "\n\n"))
        #expect(message.hasSuffix("1. [Codex] 整理材料\n2. [Claude] 核对数量"))
        #expect(plan.message(goal: " \n", lead: "codex", apps: apps, catalog: .builtin) == nil)
        #expect(plan.message(goal: goal, lead: "codex", apps: ["codex"], catalog: .builtin) == nil)
        #expect(plan.message(goal: goal, lead: "codex", apps: ["claude"], catalog: .builtin) == nil)
    }

    @Test func barReviewAndCancelNeverSubmitAndDirectStillUsesOnlyTheGoal() async throws {
        let model = await NewConversationTests().demoList()
        let workspace = model.workspace
        model.startNew(app: "codex", folder: "D:/fixture", text: "just this")
        workspace.reviewPlan()
        await model.applying?.value
        await workspace.settle()
        let owner = try #require(workspace.key)
        #expect(workspace.newPlan.reviewing == owner)
        workspace.newPlan.save(.init("my extra step"), at: 0)
        workspace.create() // The shortcut on the covered composer must not bypass review.
        #expect(!workspace.busy)
        workspace.newPlan.cancel()
        workspace.confirmPlan(for: owner, apps: ["codex"])
        #expect(model.jobs.jobs.isEmpty && !workspace.busy)
        #expect(workspace.saved["first_message"].string() == "just this")
        workspace.close()
        await NewConversationTests().openSheet(model, app: "codex")
        workspace.reviewPlan()
        #expect(workspace.newPlan.steps.first?.title == "my extra step")
        workspace.newPlan.cancel()
        workspace.create()
        await workspace.settle()
        #expect(model.jobs.jobs.first?.text == "just this")
        #expect(workspace.newPlan.steps.isEmpty)
    }

    @Test func oneConfirmedJobKeepsTheRequestAndAllExtrasEvenAfterAFailedPreflight() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "deepseek", folder: "D:/fixture")
        let workspace = model.workspace
        let key = try #require(workspace.key)
        let request = workspace.saved["new_id"].string()
        let apps = ["deepseek", "codex"]
        workspace.edit("first_message", "goal")
        workspace.edit("references", [["id": "quote"]])
        workspace.edit("uploads", [["status": "failed"]])
        workspace.edit("new_model", "fixture-model")
        workspace.edit("new_effort", "high")
        workspace.setNewPermission(["value": "example", "confirm": true], confirmed: true)
        workspace.reviewPlan()
        workspace.newPlan.save(.init("Check", assistant: "codex"), at: 0)
        workspace.confirmPlan(for: key, apps: apps)
        await workspace.settle()
        #expect(workspace.error != nil && model.jobs.jobs.isEmpty)
        #expect(workspace.saved["first_message"].string() == "goal")
        #expect(workspace.newPlan.steps.first?.title == "Check")
        workspace.edit("uploads", [["status": "ready", "image": true, "meta": ["id": "photo"]],
                                   ["status": "ready", "meta": ["id": "file"]]])
        workspace.confirmPlan(for: key, apps: ["deepseek"])
        #expect(!workspace.busy)
        workspace.confirmPlan(for: key, apps: apps)
        workspace.confirmPlan(for: key, apps: apps)
        await workspace.settle()
        let job = try #require(model.jobs.jobs.first)
        #expect(model.jobs.jobs.count == 1)
        #expect(job.app == "deepseek" && job.request == request)
        #expect(job.text.hasPrefix("goal\n\n"))
        #expect(job.text.components(separatedBy: "1. [Codex] Check").count == 2)
        #expect(job.body["text"].string() == job.text)
        #expect(job.body["folder"].string() == "D:/fixture")
        #expect(job.body["settings"]["model"].string() == "fixture-model")
        #expect(job.body["settings"]["effort"].string() == "high")
        #expect(job.body["permission"].string() == "example" && job.body["permission_confirmed"].bool())
        #expect(job.body["attachments"][0].string() == "photo")
        #expect(job.body["references"].array.map { $0["id"].string() } == ["quote", "file"])
        #expect(workspace.newPlan.steps.isEmpty)
    }

    @Test func changingComputerDropsTheReviewAndRejectsOldConfirmation() async throws {
        let demo = NewConversationTests()
        let model = await demo.demoList()
        await demo.openSheet(model, app: "codex")
        let workspace = model.workspace
        let old = try #require(workspace.key)
        workspace.edit("first_message", "private")
        workspace.reviewPlan()
        workspace.newPlan.save(.init("private step"), at: 0)
        model.select(model.account!.devices[1])
        await model.settle()
        await demo.openSheet(model, app: "codex")
        #expect(workspace.key?.device != old.device)
        #expect(workspace.newPlan.reviewing == nil && workspace.newPlan.steps.isEmpty)
        workspace.edit("first_message", "new")
        workspace.reviewPlan()
        workspace.confirmPlan(for: old, apps: ["codex"])
        #expect(!workspace.busy && model.jobs.jobs.isEmpty)
    }
}
