import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
import YabStore
@testable import Fast

// Settings › AI › Hidden from AI (HiddenSites). Fixture data only: a diary of
// its own in a temporary folder, sites of the reserved names, and this Mac's
// list put back as it was.
@MainActor @Suite(.serialized)
struct HiddenSitesTests {
    static let site = "hidden-fixture.example"
    static let page = URL(string: "https://mail.hidden-fixture.example/inbox")!
    static let open = URL(string: "https://open-fixture.example/")!

    /// The list while `work` runs, and as it was after.
    static func hiding<T>(_ sites: [String] = [site], _ work: () async throws -> T) async rethrows -> T {
        let before = AIUse.hiddenSites
        AIUse.hiddenSites = sites
        defer { AIUse.hiddenSites = before }
        return try await work()
    }

    // MARK: - what a site is

    @Test func aSiteIsItselfAndEveryNameUnderIt() async {
        await Self.hiding(["example.org"]) {
            for page in ["https://example.org/", "https://www.example.org/a", "http://a.b.example.org:8080/", "https://EXAMPLE.org./",
                         "blob:https://mail.example.org/5f2c"] {
                #expect(AIUse.hidesSite(of: URL(string: page)), "\(page)")
            }
        }
    }

    @Test func aLookAlikeIsNotTheSite() async {
        await Self.hiding(["example.org"]) {
            for page in ["https://notexample.org/", "https://example.org.evil.com/", "https://example.com/?u=https://example.org/",
                         "https://example.org@evil.com/", "https://org/", "about:blank"] {
                #expect(!AIUse.hidesSite(of: URL(string: page)), "\(page)")
            }
            #expect(!AIUse.hidesSite(of: nil))
        }
        await Self.hiding([]) { #expect(!AIUse.hidesSite(of: URL(string: "https://example.org/"))) }
    }

    @Test func whatIsTypedBecomesItsSite() {
        #expect(HiddenSites.site(from: "https://www.example.org/a?b=c") == "example.org")
        #expect(HiddenSites.site(from: "  Mail.Example.org ") == "example.org")
        #expect(HiddenSites.site(from: "shop.example.co.uk") == "example.co.uk")
        #expect(HiddenSites.site(from: "http://192.168.1.4:8123/") == "192.168.1.4")
        #expect(HiddenSites.site(from: "https://münchen.example/") == "xn--mnchen-3ya.example")
        for none in ["", "bank", "co.uk", "two words.org", "file:///Users/a", "yab://settings"] {
            #expect(HiddenSites.site(from: none) == nil, "\(none)")
        }
    }

    // MARK: - the diary

    @Test func theDiaryLeavesTheSiteOutForAIAndKeepsItForYou() async {
        let (diary, folder) = DayThreadsTests.diary()
        defer { try? FileManager.default.removeItem(at: folder) }
        await diary.plant(DayThreadsTests.morning + [
            DayThreadsTests.page("https://shop.example.org/cart", "Cart · Shop", DayThreadsTests.at(15, 0)),
            DayThreadsTests.page("https://shop.example.org/orders", "Orders · Shop", DayThreadsTests.at(15, 5)),
            DayThreadsTests.page("https://notexample.org/a", "Other · Lookalike", DayThreadsTests.at(18, 0)),
            DayThreadsTests.page("https://notexample.org/b", "Other · Lookalike too", DayThreadsTests.at(18, 5)),
        ])
        await diary.rethread(DayThreadsTests.at(9, 0))
        let hidden = Diary.Reader(hidden: [], sites: ["example.org"])
        func pages(_ reader: Diary.Reader) async -> [String] {
            await SpaceHiddenFromAIDiaryTests.onQueue(diary) { diary.strings("SELECT p.url FROM pages p WHERE " + reader.page("p.key"), []) }
        }
        #expect(await pages(.person).contains { $0.contains("shop.example.org") })
        let told = await pages(hidden)
        #expect(!told.contains { $0.contains("shop.example.org") }, "\(told)")
        #expect(told.contains { $0.contains("notexample.org") })
        // A thread holding one of its pages goes too, whichever space it is in.
        let all = await SpaceHiddenFromAIDiaryTests.threads(diary, for: .person)
        let read = await SpaceHiddenFromAIDiaryTests.threads(diary, for: hidden)
        let left = all.filter { thread in !read.contains { $0.id == thread.id } }
        #expect(left.count == 1)
        #expect(left.allSatisfy { $0.pages.contains { $0.url.contains("shop.example.org") } })
        // Taken off the list, it is read again.
        #expect(await SpaceHiddenFromAIDiaryTests.threads(diary, for: Diary.Reader(hidden: [], sites: [])).count == all.count)
    }

    @Test func aReaderHoldsOutSpacesAndSitesTogether() {
        let both = Diary.Reader(hidden: ["A"], sites: ["it's.example"])
        #expect(both.page("k").contains("space IN ('A')"))
        #expect(both.page("k").contains("'.it''s.example'"))
        #expect(both.thread("t").hasPrefix("t NOT IN (SELECT thread FROM visits"))
    }

    @Test func whatAIReadsFollowsTheList() async {
        await Self.hiding { #expect(Diary.Reader.ai.sites == [Self.site]) }
        await Self.hiding([]) { #expect(Diary.Reader.ai.sites.isEmpty) }
        #expect(Diary.Reader.person.sites.isEmpty)
    }

    // MARK: - tabs and models

    @Test func aTabOnTheSiteIsHiddenInAnySpaceAnAgentsOwnToo() async {
        let w = World(); defer { w.dispose() }
        let own = Fast.Tab(bench: true), shy = Fast.Tab(shy: true)
        defer { own.close(); shy.close() }
        own.restore(url: Self.page, title: "")
        shy.restore(url: Self.page, title: "")
        await Self.hiding {
            #expect(w.browser.whyHiddenFromAI(w.user) == .site)
            #expect(w.browser.whyHiddenFromAI(own) == .site)
            #expect(w.browser.whyHiddenFromAI(shy) == .privateTab)
            #expect(!AIUse.allows(.asked, for: w.user))
            #expect(!AIUse.allows(.background, for: w.user))
            // Gone on to another site, it is an ordinary tab again.
            own.restore(url: Self.open, title: "")
            #expect(w.browser.whyHiddenFromAI(own) == nil)
        }
        // The site taken off the list: as before it was on.
        await Self.hiding([]) {
            #expect(w.browser.whyHiddenFromAI(w.user) == nil)
            #expect(AIUse.allows(.asked, for: w.user))
        }
    }

    // MARK: - an agent

    @Test(arguments: ["text", "snapshot", "shot", "agent-go", "act", "close"])
    func aTabOfYoursOnTheSiteIsRefused(verb: String) async {
        let w = World(); defer { w.dispose() }
        await Self.hiding {
            let got = await w.ask(["do": verb, "id": Bench.short(w.user), "url": Self.open.absoluteString])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            #expect(w.browser.tabs.contains { $0 === w.user })
            #expect(w.user.address == Self.page)
        }
    }

    @Test(arguments: ["open", "agent-read", "agent-browse"])
    func openingOrFetchingTheSiteIsRefusedBeforeAnyRequest(verb: String) async {
        let w = World(); defer { w.dispose() }
        await Self.hiding {
            let count = w.browser.everyTab.count
            let got = await w.ask(["do": verb, "url": Self.page.absoluteString])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            #expect(w.browser.everyTab.count == count)
        }
    }

    @Test(arguments: ["agent-go", "agent-fetch", "agent-download"])
    func anAgentsTabIsNotSentToTheSite(verb: String) async {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.open)
        await Self.hiding {
            let got = await w.ask(["do": verb, "id": Bench.short(own), "url": Self.page.absoluteString])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            #expect(own.address == Self.open)
        }
    }

    /// Where a link or a redirect leaves it: on the site, though the agent
    /// asked for another.
    @Test func anAgentsTabThatLandedOnTheSiteIsRefusedUntilItLeaves() async {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.page)
        await Self.hiding {
            for verb in ["text", "snapshot", "shot", "act", "press", "agent-eval", "settle", "handoff"] {
                let got = await w.ask(["do": verb, "id": Bench.short(own), "js": "1", "ref": "e1", "action": "click", "keys": "Enter"])
                #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(verb): \(got)")
            }
            let listed = await w.ask(["do": "agent-tabs"])
            #expect(!"\(listed)".contains("hidden-fixture"), "\(listed)")
            let left = await w.ask(["do": "agent-go", "id": Bench.short(own), "url": "http://127.0.0.1:9/"])
            #expect(left["error"] == nil, "\(left)")
            #expect(w.browser.whyHiddenFromAI(own) == nil)
        }
    }

    @Test func anAgentsTabThatLandedOnTheSiteCanBeClosed() async {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.page)
        await Self.hiding {
            let got = await w.ask(["do": "close", "id": Bench.short(own)])
            #expect(got["error"] == nil, "\(got)")
            #expect(!w.browser.everyTab.contains { $0 === own })
        }
    }

    /// Several tabs saved in one file, one of them hidden: none is.
    @Test func aHiddenTabIsNotSavedAmongOthers() async {
        let w = World(); defer { w.dispose() }
        let own = w.agentTab(at: Self.open)
        await Self.hiding {
            let got = await w.ask(["do": "agent-pdf", "format": "md", "tabs": [Bench.short(own), Bench.short(w.user)]])
            #expect(got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
        }
    }

    /// A read with no tab stops at a redirect onto the site.
    @Test func aReadDoesNotFollowARedirectOntoTheSite() async throws {
        try await Self.hiding {
            let from = try #require(URL(string: "https://open-fixture.example/go"))
            let answer = try #require(HTTPURLResponse(url: from, statusCode: 302, httpVersion: nil, headerFields: ["Location": Self.page.absoluteString]))
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            func next(_ cookies: AnswerCookies, _ url: URL) async -> URL? {
                await withCheckedContinuation { done in
                    cookies.urlSession(session, task: session.dataTask(with: from), willPerformHTTPRedirection: answer,
                                       newRequest: URLRequest(url: url)) { done.resume(returning: $0?.url) }
                }
            }
            #expect(await next(AnswerCookies(.nonPersistent(), forAgent: true), Self.page) == nil)
            #expect(await next(AnswerCookies(.nonPersistent(), forAgent: true), Self.open) == Self.open)
            // What Yab reads for the person follows it as it did.
            #expect(await next(AnswerCookies(.nonPersistent()), Self.page) == Self.page)
        }
    }

    /// By a tab there it names: each is refused where the tab is looked up
    /// (NativeControl.tab), and the tab is as it was. What names the site
    /// itself is HiddenSitesReachTests.nativeContextNamesTheSiteInNoList's.
    @Test(arguments: ["tabs.close", "tabs.group", "tabs.reorder", "tabs.pin", "tabs.rename", "site.set_zoom"])
    func noNativeActionTakesATabOnTheSite(action: String) async {
        let w = World(); defer { w.dispose() }
        let ofTab: [String: [String: Any]] = ["tabs.pin": ["value": true], "tabs.rename": ["name": "Mine"], "site.set_zoom": ["value": 2]]
        let target = ofTab[action] == nil ? ["kind": "space", "id": w.browser.spaceID.uuidString] : ["kind": "tab", "id": w.user.id.uuidString]
        let arguments = ofTab[action] ?? (action == "tabs.group" ? ["tabs": [w.user.id.uuidString], "name": "Mine"] : ["tabs": [w.user.id.uuidString]])
        await Self.hiding {
            let got = w.native(action, target: target, arguments)
            #expect(got["code"] as? String == "hidden_from_ai" && got["error"] as? String == HiddenFromAI.siteRefusal, "\(got)")
            #expect(w.browser.tabs.map(\.id) == [w.user.id] && w.user.pin == nil && w.user.name == nil && w.user.nest == nil)
        }
    }

    // MARK: - whose list it is

    @Test func anAgentCannotChangeTheList() async throws {
        let item = try #require(SettingsItem.all.first { $0.id == "ai-hidden-sites" })
        #expect(NativeActions.classification(item) == "user_only")
        #expect(!NativeSetting.all.contains { $0.id == item.id })
        let w = World(); defer { w.dispose() }
        await Self.hiding {
            // Asked as a setting it may change is: no such action.
            let target = ["kind": "application", "id": "app"]
            let known = w.native("settings.set.small-links", target: target, ["value": w.browser.prefs.smallLinks])
            #expect(known["status"] as? String == "verified", "\(known)")
            let got = w.native("settings.set." + item.id, target: target, ["value": ""])
            #expect("\(got)".contains("unsupported"), "\(got)")
            #expect(AIUse.hiddenSites == [Self.site])
        }
    }

    @Test func theCommandIsOfferedInTheStateItChanges() async {
        let w = World(); defer { w.dispose() }
        let before = HiddenSites.shared.sites
        defer { for site in HiddenSites.shared.sites where !before.contains(site) { HiddenSites.shared.remove(site) } }
        #expect(Command.hideSiteFromAI.available(in: w.browser))
        #expect(!Command.showSiteToAI.available(in: w.browser))
        MenuCommands.entries[.hideSiteFromAI]?.run(w.browser)
        #expect(AIUse.hiddenSites.contains(Self.site))
        #expect(!Command.hideSiteFromAI.available(in: w.browser))
        #expect(Command.showSiteToAI.available(in: w.browser))
        MenuCommands.entries[.showSiteToAI]?.run(w.browser)
        #expect(!AIUse.hiddenSites.contains(Self.site))
        #expect(Command.hideSiteFromAI.kept == Command.showSiteToAI.kept)
    }

    /// Settings' search brings the list into view before it is drawn, which
    /// takes its anchor on a row: a heading's is not known until then.
    @Test func theSearchFindsTheListUndrawn() async throws {
        let before = HiddenSites.shared.sites
        defer {
            for site in HiddenSites.shared.sites where !before.contains(site) { HiddenSites.shared.remove(site) }
            for site in before { HiddenSites.shared.add(site) }
        }
        for site in before { HiddenSites.shared.remove(site) }
        #expect(try await Self.rowsNamed("ai-hidden-sites") == 1)
        HiddenSites.shared.add(Self.site)
        HiddenSites.shared.add("second-fixture.example")
        #expect(try await Self.rowsNamed("ai-hidden-sites") == 1)
    }

    /// How many of the section's pieces the page can scroll to by this name.
    private static func rowsNamed(_ anchor: String) async throws -> Int {
        final class Seen { var pieces: [FormPiece] = [] }
        struct Probe: View {
            let seen: Seen
            var body: some View {
                Group(sections: HiddenSiteSettings()) { sections in
                    let built = FormPiece.all(Array(sections))
                    Color.clear.onAppear { seen.pieces = built }
                }
            }
        }
        let seen = Seen()
        let window = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 500, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Probe(seen: seen))
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        for _ in 0..<100 where seen.pieces.isEmpty {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!seen.pieces.isEmpty)
        return seen.pieces.filter { $0.id == AnyHashable(anchor) }.count
    }

    // MARK: - the fixture

    /// A window with a tab of yours on the site, in an ordinary space, and an
    /// agent asking over the socket.
    @MainActor final class World {
        let browser = Browser(windowID: UUID())
        let bench = Bench()
        let session = Agents.shared.attach(name: "Hidden site fixture")
        let user = Fast.Tab()
        let previousBench = Store.settings.object(forKey: "bench")

        init() {
            _ = NSApplication.shared
            Store.settings.set(true, forKey: "bench")
            browser.spaces = [Space(id: browser.spaceID, name: "Personal", icon: "🏠", ownSignIns: false)]
            user.restore(url: HiddenSitesTests.page, title: "Hidden fixture page")
            browser.lay([user])
            browser.activeID = user.id
            bench.start(for: browser)
        }

        func agentTab(at url: URL) -> Fast.Tab {
            let tab = Fast.Tab(bench: true)
            tab.restore(url: url, title: "Agent fixture page")
            tab.agent = session.id
            browser.lay(browser.tabs + [tab])
            return tab
        }

        func ask(_ values: [String: Any]) async -> [String: Any] {
            var request = values
            request["session"] = session.id
            let path = Bench.socket.path
            return await withCheckedContinuation { continuation in
                DispatchQueue.global().async { continuation.resume(returning: Wire.ask(path, request)) }
            }
        }

        func native(_ action: String, target: [String: String], _ arguments: [String: Any]) -> [String: Any] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let control = NativeControl(file: folder.appendingPathComponent("operations.json"))
            var got: [String: Any] = [:]
            control.handle("agent-native-apply", request: ["session": session.id, "action": action, "target": target,
                                                           "arguments": arguments, "requestId": UUID().uuidString], browser: browser) { got = $0 }
            return got
        }

        func dispose() {
            bench.stop()
            Store.settings.set(previousBench, forKey: "bench")
            Agents.shared.detach(session.id)
            for tab in browser.everyTab { tab.close() }
            browser.letGo()
        }
    }
}
