import Foundation
import Testing
@testable import TeleplyModel

extension GiltChatTests {
    @Test func processMarkersCannotEatAnExampleOrAUserMessage() {
        let marker = #"::browser-complete{title="Finished the local review"}"#
        var message = Message(id: "meta", role: "assistant", text: marker)
        message.phase = "commentary"
        #expect(ProcessReading.receipt(message))
        for example in ["    " + marker, "~~~\n" + marker + "\n~~~", "Example: " + marker, marker + "\nMore"] {
            message.text = example
            #expect(!ProcessReading.receipt(message))
        }
        message.text = marker
        message.role = "user"
        #expect(!ProcessReading.receipt(message))
        message.role = "tool"
        #expect(!ProcessReading.receipt(message))
    }

    @Test func publicProgressIsShownOnceAndSurvivesTools() throws {
        var rec = DeskRecord(key: "sample:x")
        rec.state = "running"
        rec.turn = "turn"
        rec.step = "First."
        var first = Message(id: "a", role: "assistant", text: "First. Second.\nThird.")
        first.phase = "commentary"
        var log = [Message(id: "user", role: "user", text: "Review"), first]
        func visible(_ expanded: Bool) -> String? {
            let note = ProcessReading.progress(log, rec: rec, running: true)
            return note.visibleIndex(open: expanded).map { log[$0].text }
        }
        #expect(visible(false) == first.text)
        #expect(visible(true) == nil)
        #expect(ProcessReading.progress(log, rec: rec, running: true).replacesStep)
        log.append(Message(id: "tool", role: "tool", text: "Read"))
        log.append(Message(id: "wait", role: "tool", text: "Wait"))
        var hidden = Message(id: "h", role: "assistant", text: "Private")
        hidden.phase = "commentary"
        hidden.details = ["thinking": true]
        log.append(hidden)
        var marker = Message(id: "meta", role: "assistant", text: #"::browser-complete{title="Finished the local review"}"#)
        marker.phase = "commentary"
        log.append(marker)
        #expect(visible(false) == first.text)
        var next = Message(id: "b", role: "assistant", text: "New. Still going.")
        next.phase = "commentary"
        log.append(next)
        log.append(Message(id: "again", role: "tool", text: "Wait"))
        #expect(visible(false) == next.text)
        #expect(visible(true) == nil)
        rec.state = "done"
        #expect(visible(false) == nil)
        rec.state = "running"
        log.append(Message(id: "answer", role: "assistant", text: "Finished"))
        #expect(visible(false) == nil)
        log.append(Message(id: "new", role: "user", text: "Next"))
        #expect(visible(false) == nil)
        next.details = ["activity_turn": "old"]
        log.append(next)
        #expect(visible(false) == nil)
    }

    @Test func stepClocksAndCurrentFilesAreScopedToEvidence() throws {
        let json = try JSONValue.parse(Data(#"""
        {"key":"sample:x","turn":"turn","state":"running","ended":1780000099000,
         "plan":{"total":3,"items":[{"text":"Check","state":"done","reported_at":1780000000000},
         {"text":"Review","state":"done"},{"text":"Write","state":"todo","reported_at":1780000000000}]}}
        """#.utf8))
        var rec = try #require(DeskRecord(json: json))
        let plan = try #require(rec.plan)
        #expect(plan.items.map(\.reportedAt) == [1780000000000, 0, 0])
        var tool = Message(id: "one", role: "tool", text: "Edit · View.swift")
        tool.status = "running"
        tool.turnEnded = 1780000000
        #expect(ProcessReading.eventDate(tool) == nil)
        tool.details = ["activity_turn": "turn", "time": "2026-01-02T03:04:05Z"]
        #expect(ProcessReading.eventDate(tool) != nil)
        #expect(ProcessReading.currentFile([tool], rec) == "View.swift")
        rec.turn = "next"
        #expect(ProcessReading.currentFile([tool], rec) == nil)
        rec.turn = "turn"
        tool.status = "completed"
        #expect(ProcessReading.currentFile([tool], rec) == nil)
    }
}
