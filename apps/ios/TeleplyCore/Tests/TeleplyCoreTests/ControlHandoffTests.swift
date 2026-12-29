import Foundation
import Testing
@testable import TeleplyState
import TeleplyModel

@MainActor
struct ControlHandoffTests {
    @Test func eachPressRunsOnce() {
        var h = ControlHandoff()
        let t = ContinuousClock.now
        h.submit("photos", now: t)
        let sent = h.take(), again = h.take()
        #expect(sent?.action == "photos" && sent?.isInput == true && again == nil)
        // The same press delivered twice.
        h.submit("photos", now: t + .milliseconds(500))
        #expect(h.pending == nil)
        h.submit("photos", now: t + .milliseconds(900))
        #expect(h.pending != nil)
    }

    @Test func halfAMinuteAndTheNewestOneCounts() {
        var h = ControlHandoff()
        h.submit("approve")
        // Speaking has its own way in and never comes through here.
        h.submit("voice")
        #expect(h.pending == nil)
        let t = ContinuousClock.now
        h.submit("photos", now: t)
        let waited = h.age(now: t + .seconds(12)), late = h.age(now: t + .seconds(31))
        #expect(waited == .seconds(12) && late == nil && h.pending == nil)
        h.submit("camera", now: t + .seconds(40))
        h.submit("newChat", now: t + .seconds(41))
        #expect(h.pending?.action == "newChat")
        h.submit("open", now: t + .seconds(42))
        #expect(h.pending == nil)
        for action in ["resume", "pending", "running", "place"] {
            h.submit(action)
            let sent = h.take()
            #expect(sent?.action == action && sent?.isInput == false && h.pending == nil)
        }
    }
}

@MainActor
struct ControlStageTests {
    @Test func waitsForWhatIsOverInAMoment() {
        var stage = ControlStage()
        #expect(stage.step() == .go)
        stage.active = false
        #expect(stage.step() == .wait)
        stage.active = true
        stage.entrance = .opening
        stage.covered = true
        #expect(stage.step() == .wait)
        stage.entrance = .open
        stage.moving = true
        #expect(stage.step() == .wait)
        stage.moving = false
        stage.asking = true
        #expect(stage.step(held: .seconds(20)) == .wait)
        stage.asking = false
        stage.sending = true
        #expect(stage.step(held: .seconds(4)) == .wait)
        #expect(stage.step(held: .seconds(5)) == .refuse(.busy))
    }

    @Test func puttingAwayAndSayingWhy() {
        var stage = ControlStage()
        stage.covered = true
        #expect(stage.step() == .clear)
        stage.locked = true
        #expect(stage.step() == .refuse(.busy))
        // Recording comes before everything else: a page must not close over words being said.
        stage.recording = true
        #expect(stage.step() == .refuse(.recording))
        // The page on screen says what is missing.
        stage.entrance = .closed
        #expect(stage.step() == .drop)
    }

    @Test func theWayIn() async {
        let model = makeApp()
        model.prepareSceneLaunch()
        #expect(model.entrance == .opening)
        model.activateScene()
        #expect(model.entrance == .opening)
        await model.settle()
        #expect(model.entrance == .closed)
        let signedIn = makeApp()
        await AppModelTests().signedInOnA(signedIn)
        #expect(signedIn.entrance == .open)
        // 我的电脑 only lies over the list.
        signedIn.showComputers()
        await signedIn.settle()
        #expect(signedIn.screen == .devices && signedIn.entrance == .open)
        signedIn.back()
        #expect(signedIn.screen == .chats && signedIn.entrance == .open)
        signedIn.expired = true
        #expect(signedIn.entrance != .open)
    }
}
