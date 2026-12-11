import Testing
import TeleplyModel

struct AgentModelChoiceTests {
    let options: JSONValue = [
        ["id": "gemini-3-pro", "default_effort": "low", "efforts": [["id": "low"], ["id": "high"]]],
        ["id": "claude-sonnet", "efforts": [["id": "low"]]]
    ]

    @Test func unoverriddenAntigravityUsesDetectedModelAndEffort() {
        let state = agentModelChoiceState(["options": options, "current": "", "effort": .null, "overridden": false,
                                           "detected": "gemini-3-pro", "detected_effort": "high"])
        #expect(state.inherited && state.activeModelID == "gemini-3-pro")
        #expect(state.activeEffort == "high" && state.efforts.map(\.id) == ["low", "high"])
    }

    @Test func overriddenModelUsesCurrentAndEffort() {
        let state = agentModelChoiceState(["options": options, "current": "claude-sonnet", "overridden": true,
                                           "effort": "low", "detected": "gemini-3-pro", "detected_effort": "high"])
        #expect(!state.inherited && state.activeModelID == "claude-sonnet" && state.activeEffort == "low")
    }

    @Test func oldComputerWithoutDetectedOrOverriddenKeepsLegacyBehavior() {
        let inherited = agentModelChoiceState(["options": options, "current": ""])
        #expect(inherited.inherited && inherited.efforts.isEmpty && inherited.activeModelID.isEmpty)
        let manual = agentModelChoiceState(["current": "sample", "effort": "high"])
        #expect(!manual.inherited && manual.activeModelID == "sample" && manual.activeEffort == "high")
    }

    @Test func emptyDetectedEffortFallsBackToDefaultEffort() {
        let state = agentModelChoiceState(["options": options, "overridden": false,
                                           "detected": "gemini-3-pro", "detected_effort": ""])
        #expect(state.activeEffort == "low")
    }
}
