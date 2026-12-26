import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor
struct SingleKeyNavigationTests {
    @Test func singleKeyNavigationIsOptInAndOnlyInTheMainDocument() throws {
        _ = NSApplication.shared
        try #require(Store.settings !== UserDefaults.standard)
        let key = "keys.singleNavigation"
        let saved = Store.settings.object(forKey: key)
        defer { Store.settings.set(saved, forKey: key) }
        let tab = Tab(bench: true)
        defer { tab.close() }
        let plan = PageScripts.Arming(host: "example.test", css: "")
        Store.settings.removeObject(forKey: key)
        #expect(!PageScripts.list(for: tab, plan).contains { $0.source == SingleKeyRelay.script })
        #expect(!PageScripts.chromium(for: tab, plan).contains { $0.source == SingleKeyRelay.script })

        Store.settings.set(true, forKey: key)
        let web = try #require(PageScripts.list(for: tab, plan).first { $0.source == SingleKeyRelay.script })
        #expect(web.isForMainFrameOnly && web.injectionTime == .atDocumentEnd)
        let script = try #require(PageScripts.chromium(for: tab, plan).first { $0.source == SingleKeyRelay.script })
        #expect(script.mainOnly && script.atEnd && script.world == .yab)
        #expect(ChromiumScripts.featureRelays.contains(SingleKeyRelay.name))
        #expect(tab.chromiumScriptReceiver(SingleKeyRelay.name) != nil)
    }

    @Test func browsingShortcuts() {
        let keys: [String: SingleKeyRelay.Action] = [
            "j": .command(.nextTab), "ArrowDown": .command(.nextTab),
            "k": .command(.previousTab), "ArrowUp": .command(.previousTab),
            "d": .command(.closeTab), "v": .command(.splitView), " ": .command(.newTab), "/": .command(.newTab),
            "[": .command(.back), "]": .command(.forward), "z": .command(.undoBrowserAction),
            "w": .command(.newSpace), "alt+w": .command(.renameSpace), "m": .command(.moveToSpace),
            "a": .ask, "s": .summarize, "l": .command(.copyAddress), "o": .command(.floatVideo),
            "alt+j": .move(1), "alt+k": .move(-1), "ctrl+r": .home,
        ]
        for (key, action) in keys {
            #expect(SingleKeyRelay.action(for: key, split: false) == action)
        }
        #expect(SingleKeyRelay.action(for: "x", split: false) == nil)
        #expect(SingleKeyRelay.action(for: "v", split: true) == .command(.separate))
    }

    @Test func sideShortcutsNeverFallBackToTheActiveTab() {
        let keys: [String: SingleKeyRelay.Action] = [
            "shift+d": .closePartner, "shift+l": .copyPartner, "shift+s": .summarizePartner,
            "ctrl+shift+r": .homePartner,
        ]
        for (key, action) in keys {
            #expect(SingleKeyRelay.action(for: key, split: false) == nil)
            #expect(SingleKeyRelay.action(for: key, split: true) == action)
        }
    }

    private final class Heard: NSObject, WKScriptMessageHandler {
        var keys: [String] = []
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let key = message.body as? String { keys.append(key) }
        }
    }

    @Test func scrollKeysStayWithThePageWhileFindIsOpen() async throws {
        let web = await AgentKeysTests.page("<body style='height:10000px'>Find me</body>")
        let window = NSWindow(contentRect: web.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = web
        defer { window.contentView = nil }
        let heard = Heard()
        web.configuration.userContentController.add(heard, contentWorld: Web.world, name: SingleKeyRelay.name)
        _ = try await web.callAsyncJavaScript(SingleKeyRelay.script, contentWorld: Web.world)
        _ = try await web.callAsyncJavaScript("""
            window.canceled = []
            window.addEventListener('keydown', e => canceled.push(e.defaultPrevented))
            """, contentWorld: .page)

        for op in ["selection", "recount", "close"] {
            _ = try await web.callAsyncJavaScript(Finder.script,
                arguments: ["op": op, "needle": "", "forward": true, "pictures": [:]], contentWorld: Web.world)
            _ = try await web.evaluateJavaScript("canceled.length = 0")
            #expect(AgentPage.press(web, "Space ArrowDown ArrowUp") == nil)
            for _ in 0..<100 {
                if try await web.evaluateJavaScript("canceled.length") as? Int == 3 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let canceled = try await web.evaluateJavaScript("canceled") as? [Bool]
            #expect(canceled == Array(repeating: op == "close", count: 3))
        }
        #expect(heard.keys == [" ", "ArrowDown", "ArrowUp"])
    }

    @Test func onlyUnclaimedLettersLeaveThePage() async throws {
        let web = await AgentKeysTests.page("<body><input id='field'><div id='editor' contenteditable></div></body>")
        let window = NSWindow(contentRect: web.frame, styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = web
        defer { window.contentView = nil }
        let heard = Heard()
        web.configuration.userContentController.add(heard, contentWorld: Web.world, name: SingleKeyRelay.name)
        _ = try await web.callAsyncJavaScript(SingleKeyRelay.script, contentWorld: Web.world)

        func page(_ script: String) async throws -> Any? {
            try await web.callAsyncJavaScript(script, contentWorld: .page)
        }
        func type(_ keys: String, into expression: String, expecting text: String) async throws {
            #expect(AgentPage.press(web, keys) == nil)
            for _ in 0..<100 {
                if try await page("return \(expression)") as? String == text { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Missing \(keys) in \(expression)")
        }
        _ = try await page("field.focus()")
        try await type("jk Space dv/waslmo[]z Shift+d", into: "field.value", expecting: "jk dv/waslmo[]zD")
        _ = try await page("editor.focus()")
        try await type("d", into: "editor.textContent", expecting: "d")
        _ = try await page("""
            editor.blur()
            document.body.dispatchEvent(new KeyboardEvent('keydown', {key: 'd', bubbles: true}))
            window.addEventListener('keydown', e => e.preventDefault(), {once: true})
            """)
        func check(_ keys: String, _ expected: [String]) async throws {
            heard.keys.removeAll()
            #expect(AgentPage.press(web, keys) == nil)
            for _ in 0..<100 where heard.keys.count < expected.count { try await Task.sleep(for: .milliseconds(20)) }
            #expect(heard.keys == expected)
        }
        try await check("d Shift+j jkdv/waslmo[]z", Array("jkdv/waslmo[]z").map(String.init))
        try await check("Shift+d Shift+l Shift+s", ["shift+d", "shift+l", "shift+s"])
        try await check("Alt+j Alt+k Alt+w", ["alt+j", "alt+k", "alt+w"])
        try await check("Ctrl+r Ctrl+Shift+r", ["ctrl+r", "ctrl+shift+r"])
        try await check("Space ArrowDown ArrowUp", [" ", "ArrowDown", "ArrowUp"])
    }
}
