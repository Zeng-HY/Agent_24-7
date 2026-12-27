import Foundation
import Synchronization
import Testing
@testable import TeleplyDemo
@testable import TeleplyModel

private final class SampleTime: Sendable {
    private let ticks = Mutex<Int64>(0)
    func move(_ seconds: Int64) { ticks.withLock { $0 += seconds * 1_000 } }

    func desk(english: Bool = false) -> DemoDesk {
        DemoDesk(english: english, clock: { self.ticks.withLock { $0 } }, wait: { _ in self.move(1) })
    }
}

private func data(_ response: RelayResponse?) throws -> JSONValue {
    let reply = try #require(response)
    #expect(reply.status == 200)
    return try JSONValue.parse(reply.body)
}

private func frame(_ chunk: [UInt8]?) throws -> DeskFrame {
    var parser = ServerSentEventParser()
    let events = try parser.feed(chunk ?? [])
    let event = try #require(events.first)
    return DeskFrame(name: event.event ?? "", data: try JSONValue.parse(Data(event.data.utf8)))
}

private func snapshot(_ desk: DemoDesk) async throws -> DeskBook {
    var stream = desk.feed(rows: 40).makeAsyncIterator()
    let first = try frame(await stream.next())
    #expect(first.name == "snapshot")
    return DeskBook().take(first, own: 0)
}

private func reply(_ card: DeskCard, _ key: String, _ option: String) -> JSONValue {
    .object(DeskSay(option: option).into(["key": .string(key), "qid": .string(card.qid), "pending_id": .string(card.id),
                                        "request_id": "00000000000000000000000000000001"]))
}

/// The first Chinese character or full-width mark. The Mac's own "Han" counts the middle dot of an English line as well.
private func chinese(_ text: String) -> Unicode.Scalar? {
    text.unicodeScalars.first { scalar in
        switch scalar.value {
        case 0x3000...0x303F, 0x3400...0x9FFF, 0xFF01...0xFF5E: true
        default: false
        }
    }
}

struct DemoDeskTests {
    @Test func quarterlyReviewIsNotAWordDocument() throws {
        let zipHeader: [UInt8] = [0x50, 0x4B]
        for english in [false, true] {
            let desk = DemoDesk(english: english)
            let deck = try #require(desk.file("ppt"))
            #expect(deck.starts(with: zipHeader))
            var papers = Set<Data>()
            for id in ["paper", "revised", "trip", "trip-both", "cv", "toast", "cust", "bill"] {
                let document = try #require(desk.file(id))
                #expect(document.starts(with: zipHeader) && deck != document)
                papers.insert(document)
            }
            // Every name opens a paper of its own.
            #expect(papers.count == 8)
        }
    }

    @Test func firstPageAndChanges() async throws {
        let time = SampleTime(), desk = time.desk()
        var stream = desk.feed(rows: 40).makeAsyncIterator()
        var small = desk.feed(rows: 1).makeAsyncIterator()
        let first = try frame(await stream.next())
        let limited = try frame(await small.next())
        #expect(limited.data["rows"].array.count == 1)
        #expect(limited.data["more"].bool())
        #expect(first.data["live"].array.count == 32)
        #expect(first.data["rows"].array.count == 17)
        #expect(!first.data["more"].bool())
        for raw in first.data["live"].array {
            let record = try #require(DeskRecord(json: raw))
            #expect(record.key == record.app + ":" + record.id)
            #expect(!record.title.isEmpty)
            #expect(record.cards.count == raw["cards"].array.count)
        }
        for raw in first.data["rows"].array {
            let row = try #require(DeskRow(json: raw))
            #expect(row.items.count == min(row.count, 8))
            #expect(!row.apps.isEmpty)
        }
        let book = DeskBook().take(first, own: 0)
        #expect(book.list.count == 17)
        #expect(book.live.values.filter { !$0.seen }.map(\.id) == ["paper"])
        #expect(book.live.values.filter { $0.state == "waiting" }.count == 2)
        #expect(book.live.values.filter { $0.state == "running" }.count == 2)
        #expect(book.live["codex:cust"]?.plan?.count.at == 2)
        #expect(book.live["antigravity:ppt"]?.plan?.count.at == 4)
        #expect(book.rows["obj:paper"]?.count == 3)
        #expect(book.rows["obj:move"]?.count == 14)
        #expect(book.rows["obj:move"]?.apps.count == 4)
        #expect(book.rows["one:deepseek:rent"]?.pinned == true)
        #expect(book.live["claude:paper"]?.made.first?.name == "第三章 参考文献.docx")
        let beat = try frame(await stream.next())
        #expect(beat.name == "beat")
        #expect(beat.data["now"].int64() - first.data["now"].int64() == 4_000)
        time.move(56)
        let change = try frame(await stream.next())
        #expect(change.name == "change")
        #expect(change.data["put"].array.count == 2)
        #expect(change.data["rows"].array.count == 2)
        let result = book.take(change, own: 60_000)
        for (key, kind) in [("codex:cust", "excel"), ("antigravity:ppt", "ppt")] {
            #expect(result.live[key]?.state == "done")
            #expect(result.live[key]?.made.first?.kind == kind)
        }
        let second = try frame(await small.next())
        #expect(second.name == "change")
        #expect(second.data["put"].array.count == 2)
        #expect(second.data["order"].array.count == 1)
        #expect(second.data["seq"].int64() > change.data["seq"].int64())
    }

    @Test func answersAndRetries() async throws {
        for (key, option) in [("claude:trip", "nara"), ("claude:trip", "both"), ("deepseek:gift", "1000"),
                              ("deepseek:gift", "1200"), ("deepseek:gift", "1500")] {
            let time = SampleTime(), desk = time.desk()
            let first = try await snapshot(desk)
            let card = try #require(first.live[key]?.cards.first)
            let request = reply(card, key, option)
            let accepted = try data(desk.post("/api/desk/answer", request))
            #expect(accepted["ok"].bool())
            time.move(3)
            _ = try data(desk.post("/api/desk/answer", request))
            let step = try await snapshot(desk)
            #expect(step.live[key]?.plan?.done == 1)
            #expect(step.live[key]?.cards.isEmpty == true)
            time.move(6)
            let done = try await snapshot(desk)
            #expect(done.live[key]?.state == "done")
            #expect(done.live[key]?.latest.isEmpty == false)
            if key == "claude:trip" { #expect(done.live[key]?.made.first?.kind == "word") }
        }
    }

    @Test func followUpAndApproval() async throws {
        let time = SampleTime(), desk = time.desk()
        let body: JSONValue = ["app": "claude", "id": "paper", "request_id": "paper-followup", "text": "Check the missing pages"]
        _ = try data(desk.post("/api/chat/send", body))
        for index in 0...3 {
            let book = try await snapshot(desk)
            let entry = try #require(book.live["claude:paper"])
            if index < 3 {
                #expect(entry.plan?.done == index)
                #expect(entry.made.isEmpty)
            } else {
                #expect(entry.state == "done")
                #expect(entry.made.count == 1)
            }
            time.move(3)
        }
        _ = try data(desk.post("/api/codex/send", ["id": "disk", "text": "Remove the games", "request_id": "cleanup"]))
        time.move(60)
        let waiting = try await snapshot(desk)
        let card = try #require(waiting.live["codex:disk"]?.cards.first)
        #expect(card.kind == "approval")
        #expect(card.questions.first?.options.last?.danger == true)
        #expect(!card.detail.isEmpty)
        let stale = desk.post("/api/desk/answer", ["key": "codex:disk", "qid": .string(card.qid), "pending_id": "old", "option_key": "once"])
        #expect(stale?.status == 409)
        _ = try data(desk.post("/api/desk/answer", reply(card, "codex:disk", "once")))
        time.move(3)
        let done = try await snapshot(desk)
        #expect(done.live["codex:disk"]?.state == "done")
        #expect(done.live["codex:disk"]?.latest.contains("41 GB") == true)
    }

    @Test func hideAndRestore() async throws {
        let desk = SampleTime().desk()
        let row = "one:deepseek:rent"
        for away in [true, false] {
            _ = try data(desk.post("/api/desk/hide", ["id": .string(row), "on": .bool(away)]))
            let book = try await snapshot(desk)
            #expect(book.order.contains(row) != away)
            let found = DeskFound(try data(desk.get("/api/desk/find", ["hidden": "1"])))
            #expect(found.hits.first?.row == (away ? row : nil))
        }
        for pending in [true, false] {
            let tasks = DeskFound(try data(desk.get("/api/desk/find", ["by": "program"])))
            #expect(tasks.pending == pending)
            #expect(tasks.hits.count == 3)
        }
    }

    @Test func createAndHandOff() async throws {
        let time = SampleTime(), desk = time.desk()
        let request: JSONValue = ["app": "codex", "text": "123456789012345", "request_id": "new"]
        let sent = try data(desk.post("/api/chat/new", request))
        #expect(sent["state"] == "creating")
        let accepted = try data(desk.get("/api/chat/new/state", ["request_id": "new"]))
        #expect(accepted["state"] == "accepted")
        #expect(accepted["title"] == "123456789012")
        let repeated = try data(desk.post("/api/chat/new", request))
        #expect(repeated["id"] == accepted["id"])
        let id = accepted["id"].string()
        let first = try await snapshot(desk)
        #expect(first.live["codex:" + id]?.state == "running")
        #expect(first.list.count == 18)
        time.move(9)
        let done = try await snapshot(desk)
        #expect(done.live["codex:" + id]?.latest == "好了，先做了一版。")
        let body: JSONValue = ["app": "antigravity", "parent": ["app": "codex", "id": .string(id)], "quote": "draft", "text": "Review it", "request_id": "side"]
        let side = try data(desk.post("/api/console/sidechat/create", body))
        let next = try await snapshot(desk)
        let row = try #require(next.rows["one:codex:" + id])
        #expect(row.count == 2)
        let child = "antigravity:" + side["id"].string()
        #expect(row.items.first(where: { $0.key == child })?.parent == "codex:" + id)
        time.move(9)
        let finished = try await snapshot(desk)
        #expect(finished.live[child]?.state == "done")
    }

    @Test func bothLanguagesAndFiles() async throws {
        for english in [false, true] {
            let time = SampleTime(), desk = time.desk(english: english)
            let transport = DemoTransport(world: DemoWorld(desk: desk))
            func check(_ value: JSONValue) throws {
                let text = String(decoding: try value.encoded(), as: UTF8.self)
                if english { #expect(chinese(text) == nil) }
            }
            for _ in 0..<2 {
                var stream = desk.feed(rows: 40).makeAsyncIterator()
                let first = try frame(await stream.next())
                try check(first.data)
                for raw in first.data["live"].array {
                    let record = try #require(DeskRecord(json: raw))
                    #expect(!record.thing.isEmpty)
                    let query = ["app": record.app, "id": record.id]
                    let history = try data(transport.computer(DemoData.computerA, "/api/chat", query))
                    try check(history)
                    let messages = try history["messages"].array.map(parseMessage)
                    #expect(messages.count >= 2)
                    let files = try data(desk.get("/api/chat/files", query))
                    try check(files)
                    for made in record.made {
                        let entry = try #require(files["items"].array.first)
                        #expect(entry["path"].string() == made.path)
                        #expect(desk.file(entry["id"].string())?.count == Int(made.size))
                        if made.kind == "picture" {
                            let picture = try #require(desk.get("/api/desk/made", ["key": record.key, "n": "0"]))
                            #expect(picture.body.count <= 12_288)
                            #expect(picture.body == desk.file(entry["id"].string()))
                        }
                    }
                    let choices = try data(desk.get("/api/desk/choices", ["key": record.key]))
                    try check(choices)
                    if record.app != "antigravity" {
                        #expect(DeskChoices(choices).models.count == 2)
                        #expect(DeskChoices(choices).permissions.count == 2)
                    }
                }
                time.move(60)
            }
            try check(data(desk.get("/api/agents", [:])))
            try check(data(desk.get("/api/desk/find", ["by": "program"])))
            try check(data(desk.get("/api/chat/projects", [:])))
            try check(data(desk.get("/api/chat/folders", [:])))
            try check(data(desk.get("/api/file/text", ["file": "web"])))
            #expect(transport.computer(DemoData.computerB, "/api/desk/find", [:]).status == 404)
        }
    }

    @Test func everyAssistantSendsAndReportsBack() async throws {
        let time = SampleTime(), desk = time.desk(english: true)
        let initial = try await snapshot(desk)
        for chat in initial.live.values {
            let app = chat.app
            let route = app == "claude" ? "chat" : app == "antigravity" ? "agents/antigravity" : app
            let request: JSONValue = ["app": .string(app), "id": .string(chat.id), "request_id": .string(chat.key), "text": "Check again"]
            let result = try data(desk.post("/api/" + route + "/send", request))
            #expect(result["accepted"].bool())
            let receipt = app == "claude" ? "agents/claude" : route
            let known = try data(desk.get("/api/" + receipt + "/receipt", ["id": chat.id, "request_id": chat.key]))
            #expect(known["result"] == result)
            let state = try data(desk.get("/api/" + app + "/state", ["id": chat.id]))
            #expect(state["questions"].array.isEmpty)
            #expect(state["capabilities_now"]["send_modes"] == ["send", "steer"])
        }
        for _ in 0..<4 {
            var iterator = desk.feed(rows: 40).makeAsyncIterator()
            let event = try frame(await iterator.next())
            let text = String(decoding: try event.data.encoded(), as: UTF8.self)
            #expect(chinese(text) == nil)
            time.move(3)
        }
        let end = try await snapshot(desk)
        #expect(end.live.values.filter { $0.active }.map(\.id) == ["disk"])
        let approval = try #require(end.live["codex:disk"]?.cards.first)
        _ = try data(desk.post("/api/desk/answer", reply(approval, "codex:disk", "deny")))
        time.move(60)
        let disk = try data(desk.get("/api/desk/said", ["key": "codex:disk"]))
        #expect(disk["text"] == "Both folders are untouched.")
    }

    @Test func rowEditsAndQueue() async throws {
        let time = SampleTime(), desk = time.desk()
        var stream = desk.feed(rows: 40).makeAsyncIterator()
        let first = try frame(await stream.next())
        var book = DeskBook().take(first, own: 0)
        _ = try data(desk.post("/api/desk/seen", ["key": "claude:paper"]))
        _ = try data(desk.post("/api/desk/pin", ["id": "obj:paper", "on": true]))
        _ = try data(desk.post("/api/desk/name", ["id": "obj:paper", "name": "Thesis"]))
        _ = try data(desk.post("/api/desk/set", ["key": "claude:paper", "model": "opus"]))
        let changed = try frame(await stream.next())
        book = book.take(changed, own: 0)
        #expect(book.live["claude:paper"]?.seen == true)
        #expect(book.live["claude:paper"]?.pick("model")?.label == "Opus")
        #expect(book.rows["obj:paper"]?.name == "Thesis")
        #expect(book.rows["obj:paper"]?.pinned == true)
        #expect(changed.data["put"].array.count == 3)
        #expect(changed.data["rows"].array.count == 1)

        let queued: JSONValue = ["id": "cust", "request_id": "later", "intent": "after_turn", "text": "Split into tabs"]
        _ = try data(desk.post("/api/codex/send", queued))
        let pending = try await snapshot(desk)
        #expect(pending.live["codex:cust"]?.queue.first?.rid == "later")
        _ = try data(desk.post("/api/desk/queue", ["key": "codex:cust", "id": "later", "do": "now"]))
        _ = try data(desk.post("/api/desk/stop", ["key": "codex:cust"]))
        time.move(60)
        let stopped = try await snapshot(desk)
        #expect(stopped.live["codex:cust"]?.state == "stopped")
        #expect(stopped.live["codex:cust"]?.queue.isEmpty == true)
    }

    @Test func answerArrives() async throws {
        let time = SampleTime()
        let demo = DemoTransport(world: DemoWorld(desk: time.desk()))
        let base = "https://example.invalid/d/" + DemoData.computerA
        let url = try #require(URL(string: base + "/api/events?app=claude&id=paper"))
        let request = RelayRequest(method: .get, url: url, headers: [:], deadline: 10)
        let stream = try await demo.stream(request)
        var reader = stream.chunks.makeAsyncIterator()
        var reducer = StreamReducer(chat: "paper", app: "claude")
        let history = try data(demo.computer(DemoData.computerA, "/api/chat", ["app": "claude", "id": "paper"]))
        let first = try frame(await reader.next()).data
        #expect(first["chat"]["messages"] == history["messages"])
        let initial = try reducer.accept(first)
        let snapshot = try #require(initial)
        #expect(snapshot.snapshot && snapshot.seq == 1)
        #expect(snapshot.messages.count == 2)
        #expect(!snapshot.hasMore)

        let rid = "00000000000000000000000000000042"
        let text = "Check the missing page numbers again."
        let body: JSONValue = ["app": "claude", "id": "paper", "text": .string(text), "request_id": .string(rid)]
        let send = try #require(URL(string: base + "/api/chat/send"))
        let post = RelayRequest(method: .post, url: send, headers: [:], body: try body.encoded(), deadline: 10)
        let response = try await demo.send(post)
        #expect(response.status == 200)
        let second = try frame(await reader.next()).data
        #expect(second["messages"][0]["client_request_id"].string() == rid)
        let sent = try reducer.accept(second)
        let echo = try #require(sent)
        #expect(!echo.snapshot && echo.seq == 2)
        #expect(echo.messages.count == 1)
        #expect(echo.messages.first?.role == "user")
        #expect(echo.messages.first?.text == text)
        #expect(echo.messages.first?.request == rid)

        time.move(9)
        let third = try frame(await reader.next()).data
        let received = try reducer.accept(third)
        let answer = try #require(received)
        #expect(!answer.snapshot && answer.seq == 3)
        #expect(answer.messages.count == 1)
        #expect(answer.messages.first?.role == "assistant")
        #expect(answer.messages.first?.text.contains("3 条都查到了") == true)

        // Reopening starts its own sequence even when nothing changed since the last update.
        let reopened = try await demo.stream(request)
        var again = reopened.chunks.makeAsyncIterator()
        let latest = try frame(await again.next()).data
        var fresh = StreamReducer(chat: "paper", app: "claude")
        let replay = try fresh.accept(latest)
        let complete = try #require(replay)
        #expect(complete.snapshot && complete.seq == 1)
        let expected = snapshot.messages + echo.messages + answer.messages
        #expect(complete.messages == expected)

        let quiet = try await DemoTransport(world: DemoWorld()).stream(request)
        #expect(quiet.status == 200)
        let read = Task {
            var iterator = quiet.chunks.makeAsyncIterator()
            return try await iterator.next()
        }
        await Task.yield()
        read.cancel()
        let chunk = try await read.value
        #expect(chunk == nil)
    }

    @Test func onlyTheNewComputerStreams() async throws {
        let url = try #require(URL(string: "https://example.invalid/d/" + DemoData.computerA + "/api/desk/feed?rows=2"))
        let request = RelayRequest(method: .get, url: url, headers: [:], deadline: 10)
        let demo = DemoTransport(world: DemoWorld(desk: SampleTime().desk()))
        let stream = try await demo.stream(request)
        var iterator = stream.chunks.makeAsyncIterator()
        let snapshot = try frame(await iterator.next())
        #expect(snapshot.data["rows"].array.count == 2)

        let old = DemoTransport()
        #expect(old.computer(DemoData.computerA, "/api/desk/find", [:]).status == 404)
        let quiet = try await old.stream(request)
        #expect(quiet.status == 200)
        let read = Task {
            var iterator = quiet.chunks.makeAsyncIterator()
            return try await iterator.next()
        }
        await Task.yield()
        read.cancel()
        let chunk = try await read.value
        #expect(chunk == nil)
    }
}
