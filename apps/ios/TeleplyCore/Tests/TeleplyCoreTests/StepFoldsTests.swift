import Foundation
import Testing
import TeleplyDemo
@testable import TeleplyModel
@testable import TeleplyState

/// What was unfolded stays unfolded (the old complaint: 展开的步骤自己又收起来了), on whatever way the page changes around it
/// (Android StepFoldsTest).
@MainActor
struct StepFoldsTests {
    private func step(_ number: Int, _ aliases: String...) -> Message {
        var message = Message(id: "s\(number)", role: "tool", text: "第 \(number) 步")
        message.aliases = aliases
        return message
    }
    private func run(_ folds: StepFolds, _ steps: Message...) -> String { folds.run(steps[...]) }

    @Test func whatWasUnfoldedStaysWhenTheFirstStepLeavesThePage() {
        let folds = StepFolds(), name = run(folds, step(1), step(2), step(3))
        #expect(!folds.isOpen(name, live: false), "over: one line")
        folds.turn(name, open: true)
        // A long turn: the page holds the newest rows only, and the first two steps are no longer among them.
        #expect(folds.isOpen(run(folds, step(3), step(4)), live: false))
    }

    @Test func whatWasFoldedOrUnfoldedStaysWhenEarlierMessagesCome() {
        let folds = StepFolds()
        folds.turn(run(folds, step(3), step(4)), open: true)
        let all = run(folds, step(1), step(2), step(3), step(4))
        #expect(folds.isOpen(all, live: false), "the run begins earlier now and is the same run")
        folds.turn(all, open: false)
        #expect(!folds.isOpen(run(folds, step(4), step(5)), live: true))
    }

    @Test func aStepIsKnownByItsOtherNameToo() {
        let folds = StepFolds()
        folds.turn(run(folds, step(1)), open: true)
        #expect(folds.isOpen(run(folds, step(7, "s1"), step(2)), live: false))
    }

    @Test func aRunUnderWayIsOpenAndFoldsWhenItIsOver() {
        let folds = StepFolds(), name = run(folds, step(1), step(2))
        #expect(folds.isOpen(name, live: true))
        folds.reading(name, false)
        #expect(!folds.isOpen(name, live: false), "he follows the end of the page: one line again")
    }

    @Test func whatIsBeingReadDoesNotCloseWhenTheTurnIsOver() {
        let folds = StepFolds(), name = run(folds, step(1), step(2))
        folds.reading(name, true)
        #expect(folds.isOpen(name, live: false), "it is over and he is still reading it")
        folds.turn(name, open: false)
        #expect(!folds.isOpen(name, live: true), "his own choice counts more")
        folds.turn(name, open: true)
        folds.arrive()
        #expect(folds.isOpen(name, live: false), "back in the conversation: his choice is kept")
    }

    @Test func openedAgainOnlyWhatWasUnfoldedByHandStands() {
        let folds = StepFolds(), name = run(folds, step(1))
        folds.reading(name, true)
        folds.arrive()
        #expect(!folds.isOpen(name, live: false))
    }

    @Test func twoRunsAreTwo() {
        let folds = StepFolds(), first = run(folds, step(1)), second = run(folds, step(2), step(3))
        folds.turn(first, open: true)
        #expect(first != second && !folds.isOpen(second, live: false))
    }

    @Test func eachConversationHasItsOwnAndTheLastFortyAreKept() {
        let model = AppModel(services: AppServices(store: LocalStore(folder: temporaryFolder()), vault: MemoryCookieVault(),
                                                   transport: DemoTransport(), demo: { DemoTransport() }))
        func key(_ number: Int) -> ChatKey { ChatKey(scope: "s", device: "d", app: "codex", chat: "c\(number)") }
        let first = model.folds(of: key(0))
        #expect(model.folds(of: key(1)) !== first && model.folds(of: key(0)) === first)
        for number in 2..<41 { _ = model.folds(of: key(number)) }
        #expect(model.folds(of: key(0)) === first, "used last after the second one")
        #expect(model.stepFolds.count == 40 && !model.stepFolds.contains { $0.key == key(1) })
    }

    /// 12-23: a background command's end is no words of the person, and one grey line each made a long page of them.
    @Test func whatAProgramPutInBelongsToTheSteps() throws {
        func parsed(_ json: String) throws -> Message { try parseMessage(try JSONValue.parse(Data(json.utf8))) }
        let note = try parsed(#"{"id":"n1","role":"event","note":true,"text":"后台的命令跑完了：npm test"}"#)
        let plain = try parsed(#"{"id":"e1","role":"event","text":"停下了"}"#)
        #expect(isNote(note) && isProcess(note) && !isNote(plain) && !isProcess(plain))
        #expect(isProcess(step(1)) && !isProcess(Message(id: "a", role: "assistant", text: "改好了")))
        var asked = Message(id: "q", role: "assistant", text: "先改还是先留？")
        asked.phase = "commentary"
        #expect(isProcess(asked))
        asked.kind = "question"
        #expect(!isProcess(asked), "what is asked is not folded away")
    }
}
