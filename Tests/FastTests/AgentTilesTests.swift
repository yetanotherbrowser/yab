import AppKit
import Testing
@testable import Fast
import MailCore

@MainActor @Suite(.serialized)
struct AgentTilesTests {
    @MainActor private final class World {
        let browser = Browser(windowID: UUID())
        let session = Agents.shared.attach(name: "Layout test")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        lazy var control = NativeControl(file: file)
        let initial: AgentAsking
        let urls = ["call", "crm", "notes", "company"].map { "https://\($0).example.test/" }

        init() {
            _ = NSApplication.shared
            initial = browser.prefs.agentsAsking
            browser.prefs.agentsAsking = .bypass
            let front = Tab()
            front.restore(url: URL(string: "https://example.test/")!, title: "Reading")
            browser.lay([front])
            browser.activeID = front.id
        }

        func call(_ verb: String, _ request: [String: Any]) -> [String: Any] {
            var result: [String: Any] = [:], input = request
            input["session"] = session.id
            control.handle("agent-native-" + verb, request: input, browser: browser) { result = $0 }
            return result
        }

        func tile(_ arguments: [String: Any], space: UUID? = nil, key: String = UUID().uuidString) -> [String: Any] {
            call("apply", ["action": "tabs.tile", "requestId": key, "arguments": arguments,
                           "target": ["kind": "space", "id": (space ?? browser.spaceID).uuidString]])
        }

        func wait(_ id: String) async -> [String: Any] {
            await withCheckedContinuation { done in
                control.handle("agent-native-operation",
                               request: ["operationId": id, "session": session.id, "seconds": 10.0],
                               browser: browser) { done.resume(returning: $0) }
            }
        }

        func close() {
            control.stop(session.id, browser: browser)
            browser.prefs.agentsAsking = initial
            Agents.shared.detach(session.id)
            browser.letGo()
            try? FileManager.default.removeItem(at: file)
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
                Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            }
        }
    }

    @Test func orderedLayoutRetriesAndUndoKeepTheOriginalTab() throws {
        let w = World()
        defer { w.close() }
        let front = w.browser.activeID
        let arguments: [String: Any] = ["urls": w.urls, "layout": "grid"]
        let reply = w.tile(arguments, key: "meeting")
        #expect(reply["status"] as? String == "verified", "\(reply)")
        let change = try #require(reply["operationId"] as? String)
        let pages = Array(w.browser.tabs.dropFirst())
        #expect(pages.count == 4)
        #expect(pages.map { $0.address?.absoluteString } == w.urls.map(Optional.some))
        #expect(pages.allSatisfy { !$0.bench && !$0.shy && $0.builtPage == nil })
        #expect(w.browser.tiles?.pattern == .grid)
        #expect(w.browser.tiles?.ids == pages.map(\.id))
        #expect(w.browser.activeID == front)
        #expect(w.tile(arguments, key: "meeting")["operationId"] as? String == change)
        #expect(w.tile(arguments)["status"] as? String == "verified")
        #expect(w.browser.tabs.count == 5)
        #expect(w.call("undo", ["changeId": change])["undone"] as? Bool == true)
        #expect(w.browser.tiles == nil)
        #expect(w.browser.tabs.count == 5)
    }

    @Test func idsAreInRequestOrderAndUndoPreservesLaterEdits() throws {
        let w = World()
        defer { w.close() }
        let pages = w.urls.map { url in
            let tab = Tab()
            tab.restore(url: URL(string: url)!, title: "Test")
            return tab
        }
        w.browser.lay(w.browser.tabs + pages)
        let order = [pages[2], pages[1], pages[3]]
        let result = w.tile(["tabs": order.map { Bench.short($0) }, "layout": "left"])
        #expect(result["status"] as? String == "verified")
        #expect(w.browser.tiles?.ids == order.map(\.id))
        #expect(w.browser.tiles?.pattern == .left)
        let change = try #require(result["operationId"] as? String)
        w.browser.tiles?.shares[0] = 0.65
        #expect(w.call("undo", ["changeId": change])["status"] as? String == "conflict")
    }

    @Test func invalidBatchesHaveNoEffect() {
        let w = World()
        defer { w.close() }
        let bad: [[String: Any]] = [
            ["urls": [w.urls[0], "file:///tmp/test"], "layout": "rows"],
            ["urls": [w.urls[0], w.urls[0]], "layout": "rows"],
            ["urls": Array(w.urls.prefix(3)), "layout": "grid"],
            ["urls": w.urls, "layout": "bogus"],
            ["urls": w.urls, "layout": "grid", "at": "tomorrow"],
            ["urls": w.urls, "tabs": ["a", "b"], "layout": "grid"],
            ["tabs": ["a", "missing"], "layout": "columns"]
        ]
        for arguments in bad { #expect(w.tile(arguments)["status"] as? String != "verified") }
        #expect(w.tile(["urls": w.urls, "layout": "grid"], space: UUID())["status"] as? String != "verified")
        #expect(w.browser.tabs.count == 1)
        #expect(w.browser.tiles == nil)
    }

    @Test func rejectsPrivateAndAgentTabs() {
        let w = World()
        defer { w.close() }
        let privateTab = Tab(shy: true), agent = Tab(bench: true)
        let regular = Tab()
        for page in [privateTab, agent, regular] {
            page.restore(url: URL(string: w.urls[0])!, title: "Test")
        }
        w.browser.lay(w.browser.tabs + [privateTab, agent, regular])
        for forbidden in [privateTab, agent] {
            let reply = w.tile(["tabs": [regular.id.uuidString, forbidden.id.uuidString], "layout": "columns"])
            #expect(reply["status"] as? String != "verified")
        }
        #expect(w.browser.tiles == nil)
    }

    @Test func waitsForApprovalAndDoesNothingOnDenial() throws {
        let w = World()
        defer { w.close() }
        w.browser.prefs.agentsAsking = .ask
        let reply = w.tile(["urls": w.urls, "layout": "grid"])
        #expect(reply["status"] as? String == "needs_user")
        let id = try #require(reply["operationId"] as? String)
        w.control.decide(id, session: w.session.id, yes: false)
        #expect(w.control.changes.receipt(id, session: w.session.id)?.status == "cancelled")
        #expect(w.browser.tabs.count == 1)
        #expect(w.browser.tiles == nil)
    }

    @Test func preparesAParkedSpaceWithoutSwitching() throws {
        let w = World()
        defer { w.close() }
        let space = Space(id: UUID(), name: "Meeting", icon: "M", ownSignIns: false)
        let previous = w.browser.spaceID
        w.browser.spaces.append(space)
        w.browser.parked[space.id] = Parked(tabs: [], active: nil)
        let reply = w.tile(["urls": w.urls, "layout": "grid"], space: space.id)
        #expect(reply["status"] as? String == "verified")
        let row = try #require(w.browser.parked[space.id])
        #expect(row.tiles?.ids == row.tabs.map(\.id))
        #expect(row.tabs.count == 4)
        #expect(w.browser.spaceID == previous)
        #expect(w.browser.tiles == nil)
    }

    @Test(arguments: ["unchanged", "moved", "cancelled"])
    func scheduledMeetingChecksTheOccurrenceAgain(_ change: String) async throws {
        let w = World()
        defer { w.close() }
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())
        func meeting(at time: Date) -> Meeting {
            Meeting(id: "fixture", title: "Demo", start: time, end: time.addingTimeInterval(600), link: URL(string: w.urls[0]))
        }
        Meetings.shared.pretend([meeting(at: start)])
        defer { Meetings.shared.pretend(nil) }
        let at = Date().addingTimeInterval(3).ISO8601Format()
        let arguments: [String: Any] = ["urls": w.urls, "layout": "grid", "at": at, "meetingStart": start.ISO8601Format()]
        let reply = w.tile(arguments, key: "demo")
        #expect(reply["step"] as? String == "scheduled", "\(reply)")
        let id = try #require(reply["operationId"] as? String)
        #expect(w.tile(arguments, key: "demo")["operationId"] as? String == id)
        #expect(w.browser.tabs.count == 1)
        if change == "moved" { Meetings.shared.pretend([meeting(at: start.addingTimeInterval(900))]) }
        if change == "cancelled" { Meetings.shared.pretend([]) }
        let done = await w.wait(id)
        #expect(done["status"] as? String == (change == "unchanged" ? "verified" : "conflict"), "\(done)")
        #expect(w.browser.tabs.count == (change == "unchanged" ? 5 : 1))
        #expect(w.browser.tiles?.ids.count == (change == "unchanged" ? 4 : nil))
        let journal = try String(contentsOf: w.file, encoding: .utf8)
        #expect(!journal.contains("example.test"))
    }

    @Test func scheduledIdsCannotSubstituteANewPage() async throws {
        let w = World()
        defer { w.close() }
        let a = Tab(), b = Tab()
        a.restore(url: URL(string: w.urls[0])!, title: "First")
        b.restore(url: URL(string: w.urls[1])!, title: "Second")
        w.browser.lay(w.browser.tabs + [a, b])
        let reply = w.tile(["tabs": [a.id.uuidString, b.id.uuidString], "layout": "columns",
                            "at": Date().addingTimeInterval(3).ISO8601Format()])
        let id = try #require(reply["operationId"] as? String)
        b.restore(url: URL(string: w.urls[2])!, title: "Another page")
        let done = await w.wait(id)
        #expect(done["status"] as? String == "conflict")
        #expect(w.browser.tiles == nil)
    }

    @Test func runReturnsTheScheduledReceiptWithoutPollingForPermission() throws {
        let w = World()
        defer { w.close() }
        var calls: [String] = []
        let script = """
        return native_apply({
          action: "tabs.tile", requestId: "schedule",
          target: {kind: "space", id: "\(w.browser.spaceID.uuidString)"},
          arguments: {layout: "rows", urls: ["\(w.urls[0])", "\(w.urls[1])"],
                      at: "\(Date().addingTimeInterval(300).ISO8601Format())"}
        }).step
        """
        let answer = McpRun.run(script) { name, input in
            calls.append(name)
            let reply = w.call("apply", input)
            let data = try! JSONSerialization.data(withJSONObject: reply)
            return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
        }
        #expect(calls == ["native_apply"])
        let content = try #require(answer["content"] as? [[String: Any]])
        #expect((content.first?["text"] as? String)?.hasPrefix("scheduled") == true)
        w.control.stop(w.session.id, browser: w.browser)
        #expect(w.control.changes.receipts.last?.status == "cancelled")
        #expect(w.browser.tabs.count == 1)
    }

    @Test func scheduledOperationCanBeCancelledBeforeCreatingAnyPages() throws {
        let w = World()
        defer { w.close() }
        let reply = w.tile(["urls": w.urls, "layout": "grid", "at": Date().addingTimeInterval(300).ISO8601Format()])
        #expect(reply["status"] as? String == "running", "\(reply)")
        let id = try #require(reply["operationId"] as? String)
        #expect(w.browser.tabs.count == 1)
        _ = w.call("operation", ["operationId": id, "cancel": true])
        #expect(w.control.changes.receipt(id, session: w.session.id)?.status == "cancelled")
        #expect(w.browser.tabs.count == 1)
    }
}
