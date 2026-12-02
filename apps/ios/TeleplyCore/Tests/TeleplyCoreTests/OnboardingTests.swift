import Testing
import TeleplyModel
import TeleplyState

@Test func introductionOnlyOnFirstSignedOutLaunch() {
    for seen in [true, false] {
        for signed in [true, false] {
            for preview in [true, false] {
                #expect(Onboarding.introduction(seen: seen, signedInBefore: signed, preview: preview)
                        == (!seen && !signed && !preview))
            }
        }
    }
}

@Test func notificationOnlyBeforeSystemQuestion() {
    for seen in [true, false] {
        for asked in [true, false] {
            for preview in [true, false] {
                #expect(Onboarding.notification(seen: seen, notAsked: !asked, preview: preview)
                        == (!seen && !asked && !preview))
            }
        }
    }
}

@Test func bindingAndFirstConnection() {
    let first = Computer(id: "1", label: "", connectable: true)
    let second = Computer(id: "2", label: "", connectable: false)
    #expect(!Onboarding.bound([]))
    #expect(Onboarding.bound([second]))
    #expect(Onboarding.firstComputer([], selectedBefore: false) == nil)
    #expect(Onboarding.firstComputer([second], selectedBefore: false) == nil)
    #expect(Onboarding.firstComputer([first], selectedBefore: false) == first)
    #expect(Onboarding.firstComputer([first], selectedBefore: true) == nil)
    #expect(Onboarding.firstComputer([first, second], selectedBefore: false) == nil)
}

@MainActor @Test func leavingDemoOpensTheRealLogin() async {
    let app = makeApp()
    app.openDemo()
    app.login(name: "fixture", password: "fixture")
    await app.settle()
    #expect(app.fixture && app.account != nil)
    app.leaveDemoForLogin()
    await app.settle()
    #expect(!app.fixture)
    #expect(app.account == nil)
    #expect(app.screen == .login)
    #expect(app.forms.mode == .login)
}
