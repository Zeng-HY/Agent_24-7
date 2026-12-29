import Foundation
import Testing
@testable import TeleplyDemo
import TeleplyModel
@testable import TeleplyState

/// The rules alone: which folder is meant, what is wrong with a message that was not sent, and the order of the levels.
@MainActor
struct FolderWishRulesTests {
    private func rows(_ folders: (String, String)...) -> [JSONValue] {
        folders.map { ["path": .string($0.0), "name": .string($0.1)] }
    }

    @Test func aProjectIsFoundByItsNameAndAmongTwinsByWhereItsConversationsWork() {
        let all = rows((#"D:\work\bridge"#, "bridge"), (#"D:\old\site"#, "site"), (#"D:\new\site"#, "site"), (#"E:\x\app"#, "Shop"))
        #expect(FolderWish.project("Bridge", places: []).among(all) == #"D:\work\bridge"#)
        #expect(FolderWish.project("site", places: ["d:/new/site/"]).among(all) == #"D:\new\site"#)
        // A conversation in a folder below it, and one of the same beginning that is another folder.
        #expect(FolderWish.project("site", places: [#"D:\new\site\docs"#]).among(all) == #"D:\new\site"#)
        #expect(FolderWish.project("site", places: [#"D:\new\site2"#]).among(all) == #"D:\old\site"#)
        // The computer calls the project otherwise than its folder.
        #expect(FolderWish.project("shop", places: []).among(all) == #"E:\x\app"#)
        #expect(FolderWish.project("app", places: []).among(all) == #"E:\x\app"#)
        // No name fits: only the very place counts.
        #expect(FolderWish.project("renamed", places: [#"E:\x\app"#]).among(all) == #"E:\x\app"#)
        #expect(FolderWish.project("party", places: [#"D:\party"#]).among(all) == nil)
        #expect(FolderWish.project("party", places: []).among([]) == nil)
    }

    @Test func aProjectWithoutANameGoesByItsPath() {
        let wish = FolderWish.project(#"D:\work\bridge"#, places: ["D:/work/bridge", "D:/work/bridge/docs"])
        #expect(wish.name == "bridge" && wish.ask)
        #expect(wish.places == [#"D:\work\bridge"#, "D:/work/bridge/docs"])
        #expect(wish.likely() == #"D:\work\bridge"#)
        #expect(FolderWish.project("bridge", places: [#"C:\Users\me\.codex\worktrees\1a2b\bridge"#]).likely() == nil)
        #expect(FolderWish.project("bridge", places: [#"D:\work\bridge\docs"#]).likely() == nil)
    }

    private func job(_ message: String, folder: String = #"D:\work\bridge"#, app: String = "codex", makes: Bool = true, more: JSONValue = [:],
                     state: String = "failed", label: String = "bridge", projectless: Bool? = nil) -> NewJob {
        var pending = more.object
        pending["state"] = .string(state)
        pending["message"] = .string(message)
        return NewJob(request: "r", app: app, folder: folder, projectless: projectless ?? folder.isEmpty, label: label, text: "text",
                      body: ["folder": .string(folder), "text": "text"], pending: .object(pending), created: 1, makes: makes)
    }

    @Test func aRefusalSaysWhatIsMissingAndWhatCanBeDone() throws {
        let gone = "文件夹已移除或不存在，请重新选择项目文件夹"
        #expect(job(gone).trouble()?.answers == [.make, .folder])
        #expect(job(gone).trouble()?.title == "电脑上没有「bridge」文件夹")
        #expect(job(gone).trouble()?.failed == false)
        // The name of a project sent as if it was a place: the way the older app did it.
        #expect(job(gone, folder: "bridge").trouble()?.title == "电脑上没有「bridge」文件夹")
        #expect(job(gone, makes: false).trouble()?.answers == [.plain, .folder])
        #expect(job(gone, app: "deepseek").trouble(plain: false)?.answers == [.folder])
        #expect(job(gone, app: "deepseek").trouble()?.title == "DeepSeek 里没有「bridge」")
        // Taken in and failed later: its number cannot carry anything else.
        #expect(job(gone, more: ["request_id": "r"]).trouble()?.answers == [.folder])
        #expect(job("同名文件或文件夹已存在，请换一个名称", folder: "", projectless: false).trouble()?.answers == [.rename, .folder])
        #expect(job("同名文件或文件夹已存在，请换一个名称", folder: "", projectless: false).trouble()?.title == "电脑上已经有「bridge」这个名字了")
    }

    @Test func otherFailuresAreRedAndAnUnknownResultIsNot() throws {
        let plain = try #require(job("模型不在电脑上的模型列表里，尚未创建对话；请重新选择。").trouble())
        #expect(plain.failed && !plain.title.hasSuffix("。"))
        #expect(plain.answers == [.edit, .again])
        #expect(job("no answer", more: ["request_id": "r", "not_submitted": true]).trouble()?.answers == [.again, .edit])
        #expect(job("no answer", more: ["request_id": "r"]).trouble()?.answers == [.edit])
        let unsure = try #require(job("", state: "unconfirmed").trouble())
        #expect(!unsure.failed && unsure.answers == [.check])
        #expect(job("", more: ["id": "c"], state: "unconfirmed").trouble()?.answers == [.open, .check])
        #expect(job("", state: "creating").trouble() == nil && job("", state: "accepted").trouble() == nil)
        #expect(newJobInline(job("", state: "creating")) == "对话创建中…")
        #expect(newJobInline(job("")) == "没发出去")
    }

    @Test func theSameMessageGoesIntoAnotherFolderUnderTheSameNumber() {
        let made = job("文件夹不存在").into("bridge")
        #expect(made.request == "r" && made.folder.isEmpty && !made.projectless && made.label == "bridge" && made.state == "creating")
        #expect(made.body == ["folder": "", "new_folder": "bridge", "text": "text"])
        let plain = made.into("")
        #expect(plain.projectless && plain.label.isEmpty && plain.body == ["folder": "", "projectless": true, "text": "text"])
    }

    @Test func oneKeptByAnEarlierAppIsStillRead() throws {
        let kept = job("x")
        var fields = try JSONValue.parse(JSONEncoder().encode(kept)).object
        #expect(fields["makes"] == true)
        fields["makes"] = nil
        let old = try JSONDecoder().decode(NewJob.self, from: Data(jsonText(.object(fields)).utf8))
        #expect(!old.makes && old.body == kept.body && old.request == kept.request)
    }

    @Test func levelsRunFromLittleToMuch() {
        func sorted(_ ids: String...) -> [String] { lowFirst(ids) { $0 } }
        #expect(sorted("high", "medium", "low") == ["low", "medium", "high"])
        #expect(sorted("off", "low", "high", "max") == ["off", "low", "high", "max"])
        #expect(sorted("persistent", "ultra", "max", "xhigh", "High", "low") == ["low", "High", "xhigh", "max", "ultra", "persistent"])
        #expect(sorted("turbo", "high", "low", "fast") == ["fast", "low", "high", "turbo"])
        #expect(sorted("fast", "deep") == ["fast", "deep"])
        #expect(sorted("low", "turbo", "high") == ["low", "turbo", "high"])
        #expect(sorted() == [])
        #expect(NewChatOptions.efforts(of: ["efforts": [["id": "high"], ["id": "medium"], ["id": "low"]]]).map { $0["id"].string() } == ["low", "medium", "high"])
        let desk = DeskChoices(["model": ["options": [["value": "m", "efforts": [["value": "high"], ["value": "low"]]]]]])
        #expect(desk.models.first?.efforts.map(\.value) == ["low", "high"])
        let choice = agentModelChoiceState(["current": "m", "options": [["id": "m", "efforts": [["id": "high"], ["id": "low"]]]]])
        #expect(choice.efforts.map(\.id) == ["low", "high"])
    }
}

/// The card's list.
@MainActor
struct NewFoldersTests {
    private func row(_ path: String, _ name: String = "", own: Bool = false) -> JSONValue {
        var fields: [String: JSONValue] = ["path": .string(path), "name": .string(name)]
        if own { fields["own"] = true }
        return .object(fields)
    }

    private var rows: [JSONValue] {
        [row(#"D:\work\site"#, "site"), row(#"D:\work\notes"#), row(#"D:\home\Site"#, "Site"),
         row(#"C:\runs\2026-12-28-1"#, "2026-12-28-1", own: true), row(#"D:\work\quant"#, "quant"), row("d:/work/quant/", "quant")]
    }

    @Test func usedFromThisPhoneThenWhereTheNewestConversationsWorkThenTheComputersOrder() {
        #expect(newFolders(rows).map(\.name) == ["site", "notes", "Site", "quant"])
        #expect(newFolders(rows, recent: ["d:/work/quant"], newest: [#"D:\work\notes"#]).map(\.name) == ["quant", "notes", "site", "Site"])
        // A project's name instead of its path, as for a conversation without a record.
        #expect(newFolders(rows, newest: ["Notes"]).first?.name == "notes")
    }

    @Test func aParentOnlyBesideTheSameNameAndAConversationsOwnFolderOnlyWhenChosen() {
        let list = newFolders(rows)
        #expect(list.map(\.parent) == ["work", "", "home", ""])
        #expect(!list.contains { $0.name == "2026-12-28-1" })
        #expect(newFolders(rows, chosen: "C:/runs/2026-12-28-1").contains { $0.name == "2026-12-28-1" })
        // Chosen elsewhere, and this list does not have it.
        #expect(newFolders(rows, chosen: #"E:\far\other"#).first?.name == "other")
        #expect(newFolders([], chosen: #"E:\far\other"#).count == 1)
    }

    @Test func findsByNameAndByThePathOnlyWhenNoNameHasIt() {
        let list = newFolders(rows)
        #expect(list.find(" SITE ").map(\.name) == ["site", "Site"])
        #expect(list.find("work").map(\.name) == ["site", "notes", "quant"])
        #expect(list.find(#"d:\home"#).map(\.name) == ["Site"])
        #expect(list.find("  ") == list)
        #expect(list.find("nothing").isEmpty && list.find("/").isEmpty)
    }

    @Test func anOlderComputerSaysNothingAboutNewFolders() {
        func options(_ app: String, _ models: JSONValue, current: Bool = true) -> NewChatOptions {
            NewChatOptions(app: app, data: ["models": models], saved: [:], caps: AgentCatalogSnapshot.builtin.caps(app), current: current)
        }
        let old: JSONValue = ["models": []]
        #expect(options("claude", old).folderSilent)
        #expect(!options("claude", old, current: false).folderSilent)
        #expect(!options("deepseek", old).folderSilent)
        #expect(!options("codex", ["teleply_new": ["create_folder": false]]).folderSilent)
        #expect(options("codex", old).offersDefault && !options("deepseek", old).offersDefault)
    }
}

/// A wanted folder on its way into the draft: from this phone's list, from the computer's, and when there is none.
@MainActor
struct FolderSettlingTests {
    private let site: JSONValue = ["path": #"D:\work\site"#, "name": "site"]
    private let notes: JSONValue = ["path": #"D:\work\notes"#, "name": "notes"]

    private func workspace(_ app: String = "codex", rows: [JSONValue], current: Bool = true, reading: Bool = false,
                           makes: Bool = true) async -> WorkspaceModel {
        let client = RelayClient(origin: .default, transport: RecordingTransport { _ in RelayResponse(status: 404) },
                                 vault: MemoryCookieVault())
        let w = WorkspaceModel()
        w.bind(ChatKey(scope: "account", device: String(repeating: "a", count: 32), app: app, chat: "@new"),
               client: client, clientGeneration: 1, synthetic: true)
        await w.settle()
        w.newData = ["folders": ["items": .array(rows)],
                     "models": ["models": [["id": "m"]], "teleply_new": ["create_folder": .bool(makes), "parent_label": #"C:\Users\me\Teleply"#]]]
        w.newOptionsCurrent = true
        w.foldersCurrent = current
        w.foldersReading = reading
        return w
    }

    @Test func oneThatIsThereIsChosenAtOnce() async {
        let w = await workspace(rows: [notes, site], current: false, reading: true)
        w.wishFolder(.project("Site", places: []))
        #expect(w.wish == nil && w.saved["folder"] == site["path"])
        // It stays the one while the list is read again.
        w.foldersReading = false
        w.foldersCurrent = true
        w.settleFolder()
        #expect(w.wish == nil && w.saved["folder"] == site["path"])
    }

    @Test func nothingIsCalledMissingWhileTheComputerIsAsked() async {
        let w = await workspace(rows: [notes], current: true, reading: true)
        w.pickFolder(notes["path"].string())
        w.wishFolder(.project("site", places: []))
        #expect(w.wish?.missing == false && w.saved["folder"] == notes["path"])
        w.newData = ["folders": ["items": [notes, site]], "models": w.newData["models"]]
        w.foldersReading = false
        w.settleFolder()
        #expect(w.wish == nil && w.saved["folder"] == site["path"])
    }

    @Test func oneThatIsNotThereIsAskedAboutAndNothingGoesOutMeanwhile() async {
        let w = await workspace(rows: [notes])
        w.pickFolder(notes["path"].string())
        w.pane = "new"
        w.wishFolder(.project("party", places: []))
        #expect(w.wish == FolderWish("party", ask: true, missing: true))
        #expect(w.saved["folder"] == notes["path"])
        w.folderAsked()
        #expect(w.wish?.ask == false && w.wish?.missing == true)
        w.edit("first_message", "hello")
        w.edit("new_id", "0123456789abcdef0123456789abcdef")
        w.create()
        await w.settle()
        #expect(w.error == "还没发出，草稿还在：先选好放在哪个文件夹")
        w.chooseNewFolder("party")
        #expect(w.wish == nil && w.saved["new_folder"] == "party" && w.saved["folder"] == "")
        w.close()
        #expect(w.folderAim == nil && w.saved["new_folder"] == "party")
    }

    @Test func aPlaceOnlyItsConversationsKnowIsGivenBackWhenTheComputerHasNoSuchFolder() async {
        let w = await workspace(rows: [notes], current: false, reading: true)
        w.pickFolder(notes["path"].string())
        w.wishFolder(.project("site", places: [#"D:\old\site"#]))
        #expect(w.wish == nil && w.saved["folder"] == #"D:\old\site"#)
        w.foldersReading = false
        w.foldersCurrent = true
        w.settleFolder()
        #expect(w.wish?.missing == true && w.wish?.name == "site" && w.saved["folder"] == notes["path"])
    }

    @Test func aFolderOfTheDraftThatHasGoneIsMarkedButNotAskedAboutByItself() async {
        let w = await workspace(rows: [notes])
        w.chooseFolder(#"D:\gone\party"#, projectless: false)
        w.settleFolder()
        #expect(w.wish == FolderWish("party", places: [#"D:\gone\party"#], missing: true))
        // An assistant nobody knows the ways of is left alone, and so is a list of the last time.
        let late = await workspace(rows: [notes], current: false)
        late.chooseFolder(#"D:\gone\party"#, projectless: false)
        late.settleFolder()
        #expect(late.wish == nil)
    }

    @Test func aNewNameGoesAlongToAnotherAssistant() async {
        let w = await workspace(rows: [notes])
        w.chooseNewFolder("a/b")
        #expect(w.folderAim == nil && w.saved["new_folder"].isNull)
        w.chooseNewFolder("trip")
        #expect(w.folderAim == FolderWish("trip", make: true) && w.saved["new_folder"] == "trip")
        let other = await workspace("claude", rows: [notes])
        other.wishFolder(w.folderAim!)
        #expect(other.wish == nil && other.saved["new_folder"] == "trip")
        let old = await workspace("claude", rows: [notes], makes: false)
        old.wishFolder(w.folderAim!)
        #expect(old.wish == FolderWish("trip", make: true, missing: true) && old.saved["new_folder"].isNull)
        // Made before: that one it is.
        let made: JSONValue = ["path": "c:/users/me/teleply/trip", "name": "trip"]
        let again = await workspace(rows: [notes, made])
        again.chooseNewFolder("Trip")
        #expect(again.saved["folder"] == made["path"] && again.saved["new_folder"].isNull)
    }

    @Test func theDefaultFolderStaysTheAimThroughAnAssistantThatHasNone() async {
        let w = await workspace("claude", rows: [notes])
        w.pickFolder("")
        #expect(w.saved["projectless"] == true && w.folderAim == FolderWish(""))
        let own = await workspace("deepseek", rows: [notes])
        own.chooseFolder(notes["path"].string(), projectless: false)
        own.wishFolder(w.folderAim!)
        #expect(own.saved["folder"] == notes["path"] && own.folderAim == FolderWish("") && own.wish == nil)
        let back = await workspace(rows: [notes])
        back.wishFolder(own.folderAim!)
        #expect(back.saved["projectless"] == true && back.saved["folder"] == "")
    }

    @Test func aWorkspaceOfItsOwnMustBeOneOfTheComputers() async {
        let w = await workspace("deepseek", rows: [notes])
        w.wishFolder(.project("site", places: [#"D:\work\site"#]))
        #expect(w.wish?.missing == true)
        w.pane = "new"
        w.chooseFolder(#"D:\work\site"#, projectless: false)
        w.edit("first_message", "hello")
        w.edit("new_id", "0123456789abcdef0123456789abcdef")
        w.create()
        await w.settle()
        #expect(w.error == "还没发出，草稿还在：请从电脑现有的工作区中选择")
    }
}

/// The whole way on the demo: a project held in the list, another assistant, and a message that was turned away.
@MainActor
struct FolderFlowTests {
    private let demo = NewConversationTests()

    @Test func aHeldProjectOpensThePanelInItsFolder() async {
        let model = await demo.demoList()
        #expect(model.startIn(.project("固定测试项目", places: []), app: "codex"))
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.workspace.pane == "new" && model.workspace.wish == nil)
        #expect(model.workspace.saved["folder"] == "D:/fixture")
        // Something else is open: nothing happens.
        #expect(!model.startIn(.project("固定测试项目", places: []), app: "codex"))
        model.workspace.close()
        #expect(model.startIn(.project("没有这个", places: []), app: "codex"))
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.workspace.wish == FolderWish("没有这个", ask: true, missing: true))
        #expect(model.workspace.saved["folder"] == "D:/fixture")
        model.workspace.close()
        #expect(model.workspace.wish == nil)
        #expect(model.startIn(.project("", places: []), app: "codex"))
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.workspace.saved["projectless"] == true && model.workspace.saved["folder"] == "")
    }

    @Test func aRefusedMessageGoesOutAgainUnderItsNumberOrComesBackWithItsPictures() async throws {
        let model = await demo.demoList()
        await demo.openSheet(model, app: "codex")
        let id = "0123456789abcdef0123456789abcdef"
        let picture: JSONValue = ["id": "photo", "name": "a.jpg"]
        var job = NewJob(request: id, app: "codex", folder: "D:/gone", projectless: false, label: "gone", text: "hello", images: [picture],
                         body: ["request_id": .string(id), "app": "codex", "folder": "D:/gone", "text": "hello"],
                         pending: ["state": "failed", "message": "文件夹已移除或不存在，请重新选择项目文件夹"], created: 1, makes: true)
        model.workspace.close()
        model.jobs.put(job)
        #expect(job.refused && model.jobs.settled(job))
        model.openJob(job)
        await model.settle()
        // Its page says what is wrong, and the computer is not asked about a message it never took.
        #expect(model.chat?.id == job.preview && model.jobs.working.isEmpty)
        #expect(await model.restoreJob(job))
        await model.settle()
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.jobs.jobs.isEmpty && model.screen == .chats)
        #expect(model.workspace.saved["first_message"] == "hello" && model.workspace.saved["new_id"] == .string(id))
        #expect(model.workspace.saved["uploads"][0]["meta"] == picture && model.workspace.saved["uploads"][0]["status"] == "ready")
        #expect(model.workspace.wish?.missing == true && model.workspace.wish?.ask == false)
        #expect(!(await model.restoreJob(job)))

        job.request = "f123456789abcdef0123456789abcdef"
        model.jobs.put(job)
        model.sendJob(job, into: "gone")
        #expect(model.jobs.current(job.request)?.state == "creating" && model.jobs.current(job.request)?.label == "gone")
        #expect(model.jobs.current(job.request)?.body["new_folder"] == "gone")
        // A second tap on the card that is going away.
        model.sendJob(job, into: "")
        #expect(model.jobs.current(job.request)?.body["new_folder"] == "gone")
        await model.jobs.settle()
        #expect(model.jobs.jobs.count == 1)
    }

    @Test func aChosenFolderIsLookedForAtTheOtherAssistant() async throws {
        let model = await demo.demoList()
        await model.loadTreeAndSettle()
        await demo.openSheet(model, app: "codex")
        model.workspace.pickFolder("D:/fixture")
        let other = try #require(model.sideChatApps.first { $0 != "codex" })
        model.switchNewSource(to: other)
        await model.applying?.value
        await model.workspace.settle()
        #expect(model.workspace.key?.app == other)
        #expect(model.workspace.folderAim?.name == "fixture")
        #expect(model.workspace.wish?.ask != true)
    }
}
