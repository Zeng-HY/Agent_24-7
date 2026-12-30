import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// What a page under the panel of a new conversation was, and what it has become.
@MainActor
private final class PageTurns {
    struct Turn: Equatable {
        var from: AppModel.Screen
        var to: AppModel.Screen
    }

    var seen: [Turn] = []

    init(_ model: AppModel) {
        model.leavePage = { [unowned model, self] change in
            let from = model.screen
            change()
            seen.append(Turn(from: from, to: model.screen))
        }
    }
}

/// 新建对话 on the local demo, through the whole app (Android ReaderUiScenarios new-conversation cases).
@MainActor
struct NewConversationTests {
    func demoList(device index: Int = 0) async -> AppModel {
        let model = makeApp()
        model.openDemo()
        model.login(name: "x", password: "y")
        await model.settle()
        model.select(model.account!.devices[index])
        await model.settle()
        await model.workspace.settle()
        return model
    }

    func openSheet(_ model: AppModel, app: String? = nil, folder: String = "", projectless: Bool = false) async {
        model.startNew(app: app, folder: folder, projectless: projectless)
        await model.applying?.value
        await model.workspace.settle()
    }

    /// The demo computer reports in three looks; the page's own looks wait (the test pacer never ends a wait).
    func look(_ model: AppModel) async {
        if let job = model.jobs.jobs.first { model.jobs.check(job) }
        await model.jobs.settle()
        await model.settle()
    }

    @Test func aFirstMessageBecomesAJobItsPageThenTheConversation() async {
        let model = await demoList()
        await openSheet(model, app: "codex")
        #expect(model.workspace.pane == "new")
        #expect(model.workspace.newData["folders"]["items"].array.count == 3)
        #expect(!model.workspace.saved["new_id"].string().isEmpty)
        model.workspace.chooseFolder("D:/fixture", projectless: false)
        model.workspace.edit("first_message", "写一个测试")
        model.workspace.create()
        await model.workspace.settle()
        await model.settle()
        #expect(model.workspace.pane == nil)
        #expect(model.screen == .reading && isNewPage(model.chat?.id))
        #expect(model.chat?.title == "写一个测试")
        let job = model.jobs.jobs.first
        #expect(job?.label == "固定测试项目")
        #expect(job?.body["folder"].string() == "D:/fixture")
        await model.jobs.settle()
        #expect(model.jobs.jobs.first?.state == "creating")
        await look(model)
        #expect(newJobInline(model.jobs.jobs.first!) == "发送中…")
        await look(model)
        #expect(model.chat?.id == "fixture-new-1")
        #expect(model.handoff?.text == "写一个测试")
        #expect(model.jobs.jobs.isEmpty)
        #expect(model.messages.first?.text == "写一个测试")
        model.back()
        await model.settle()
        #expect(model.chats.first?.id == "fixture-new-1")
    }

    @Test func theSheetKeepsTheProjectAndPicksButNotTheWordsOrTheRequest() async {
        let model = await demoList()
        await openSheet(model, app: "codex", folder: "D:/fixture-docs")
        #expect(model.workspace.saved["folder"].string() == "D:/fixture-docs")
        let first = model.workspace.saved["new_id"].string()
        model.workspace.edit("new_model", "fixture-model")
        model.workspace.edit("first_message", "第一条")
        model.workspace.create()
        await model.workspace.settle()
        await model.settle()
        model.back()
        await model.settle()
        await openSheet(model, app: "codex")
        #expect(model.workspace.saved["folder"].string() == "D:/fixture-docs")
        #expect(model.workspace.saved["new_model"].string() == "fixture-model")
        #expect(model.workspace.saved["first_message"].string().isEmpty)
        #expect(model.workspace.saved["new_id"].string() != first)
        #expect(model.dockJobs.count == 1)
        #expect(newJobDock(model.dockJobs[0]).hasPrefix("Codex · "))
    }

    /// A system key may put the panel away while a list lies over it: the next panel does not begin with that list.
    @Test func aListOverThePanelGoesWithIt() async {
        let model = await demoList()
        await openSheet(model, app: "codex")
        model.workspace.openPicker("chat")
        await model.workspace.settle()
        #expect(model.workspace.picker == "chat")
        model.workspace.close()
        #expect(model.workspace.picker == nil && model.workspace.pane == nil && model.workspace.data == [:])
    }

    @Test func aFirstMessageThatDidNotGoOutCanComeBackToTheSheet() async {
        let model = await demoList()
        await openSheet(model, app: "codex")
        model.workspace.edit("first_message", "fail")
        model.workspace.create()
        await model.workspace.settle()
        await model.jobs.settle()
        await model.settle()
        let job = model.jobs.jobs.first!
        #expect(job.state == "failed" && job.retryable)
        #expect(job.trouble()?.failed == true && job.trouble()?.title == newJobInline(job))
        // Its row opens its page, which asks what to do.
        model.back()
        await model.settle()
        model.openJob(job)
        await model.settle()
        #expect(model.chat?.id == job.preview)
        let turns = PageTurns(model)
        #expect(await model.restoreJob(job))
        await model.settle()
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.screen == .chats && model.jobs.jobs.isEmpty)
        #expect(model.workspace.saved["first_message"].string() == "fail")
        #expect(turns.seen == [.init(from: .reading, to: .chats)])
    }

    /// The page under the panel changes in one go, the way the app gives for it; from the main page there is nothing to change.
    @Test func anOpenConversationMakesWayForThePanel() async throws {
        let model = await demoList()
        let turns = PageTurns(model)
        await openSheet(model, app: "codex")
        #expect(turns.seen.isEmpty)
        model.workspace.close()
        for app in ["codex", "claude"] {
            model.open(try #require(model.chats.first))
            await model.settle()
            #expect(model.screen == .reading && model.chat != nil)
            turns.seen = []
            await openSheet(model, app: app)
            #expect(turns.seen == [.init(from: .reading, to: .chats)])
            #expect(model.chat == nil && model.app == app)
            #expect(model.workspace.pane == "new" && model.workspace.key?.app == app && model.workspace.key?.chat == "@new")
            model.workspace.close()
        }
    }

    @Test func continuingSendsTheSameRequestWhichIsMadeOnce() async {
        let model = await demoList()
        await openSheet(model, app: "codex")
        model.workspace.edit("first_message", "fail")
        model.workspace.create()
        await model.workspace.settle()
        await model.jobs.settle()
        await model.settle()
        let job = model.jobs.jobs.first!
        model.sendJobAgain(job)
        await model.jobs.settle()
        #expect(model.jobs.current(job.request)?.request == job.request)
        #expect(model.jobs.jobs.count == 1)
        #expect(model.jobs.current(job.request)?.state == "creating")
    }

    @Test func deepseekNeedsAWorkspaceAndAComputerWithoutClaudeStartsElsewhere() async {
        let model = await demoList()
        await openSheet(model, app: "deepseek")
        model.workspace.edit("first_message", "清理一下")
        model.workspace.create()
        await model.workspace.settle()
        #expect(model.workspace.error == "还没发出，草稿还在：DeepSeek 要选一个工作区")
        #expect(model.jobs.jobs.isEmpty)
        let other = await demoList(device: 1)
        await other.loadTreeAndSettle()
        await openSheet(other, app: "claude")
        #expect(other.workspace.key?.app == "codex")
    }

    /// The model list (and DeepSeek's permissions) are read as the sheet opens, before any menu is opened: an open
    /// iOS menu does not redraw, so a list first asked for by the menu showed 「首次读取电脑上的模型…」 (12-04).
    @Test func theSheetReadsTheModelsAndPermissionsAsItOpens() async {
        let model = await demoList()
        await openSheet(model, app: "codex")
        #expect(model.workspace.newData["models"]["models"].array.first?["id"].string() == "fixture-model")
        #expect(!model.workspace.newData.has("permissions"))
        let other = await demoList()
        await openSheet(other, app: "deepseek")
        #expect(other.workspace.newData["models"]["models"].array.first?["id"].string() == "fixture-model")
        #expect(other.workspace.newData.has("permissions"))
    }
}

extension AppModel {
    /// The sidebar read that says which apps the computer has, done.
    @MainActor func loadTreeAndSettle() async {
        loadTree(force: true)
        await settle()
    }
}
