import AppKit
import SwiftUI
import Testing
import WebKit
import YabCoreClient
@testable import Fast

/// A private Chromium tab has its pinned extensions only once the helper has
/// opened its profile as its space's private side, after the page is in front
/// and the column laid. The address drew their grid then, and the window's
/// name and New tab stayed where they were, under it, until the pointer came
/// into the column.
@MainActor
@Suite(.serialized)
struct PrivatePinnedExtensionsRoomTests {
    @Test func theColumnMakesRoomWhenThePrivateProfileOpensLate() async throws {
        _ = NSApplication.shared
        let browser = Browser(windowID: UUID(), purpose: .privateOnly)
        let prefs = browser.prefs
        let old = (prefs.sidebar, prefs.sideShut, prefs.sideWidth)
        let allowed = Store.settings.object(forKey: "extensions.private")
        prefs.sidebar = true; prefs.sideShut = false; prefs.sideWidth = 240
        Store.settings.set(true, forKey: "extensions.private")

        let factory = PageEngineFactory(kinds: [.chromium]) { tab, _ in ChromiumPage(tab: tab) }
        let tab = Fast.Tab(shy: true, engine: .chromium, factory: factory)
        tab.restore(url: URL(string: "https://private-room.invalid/")!, title: "Private")
        browser.prepare(tab)
        browser.lay([tab])
        browser.activeID = tab.id
        let name = UUID().uuidString.prefix(8).lowercased()
        let page = try #require(tab.prepareChromiumPageForAdoption(profile: "private-room-" + name))
        let space = ChromiumPrivateProfiles.Space(profile: "room-" + name, store: .nonPersistent())
        defer {
            page.retire(call: false, pictureInPicture: false)
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            browser.tabs.forEach { $0.close() }
            prefs.sidebar = old.0; prefs.sideShut = old.1; prefs.sideWidth = old.2
            Store.settings.set(allowed, forKey: "extensions.private")
            try? FileManager.default.removeItem(at: Store.file("ChromiumImports").appendingPathComponent(space.profile + ".json"))
        }

        // The space's six pinned extensions, all allowed in private tabs: more
        // than fit in the address, so they stand in rows of their own.
        let native = ChromiumExtensions.shared(profile: space.profile, store: space.store)
        let ids = ["a", "b", "c", "d", "e", "f"].map { String(repeating: $0, count: 32) }
        native.listedForTest(try ids.map { id in
            var item = try ChromiumExtensions.Item(.object(["id": .string(id), "name": .string("Fixture " + id.prefix(1)), "state": .string("ENABLED")]))
            item.incognito = true
            return item
        })
        for id in ids { try native.setPinned(id, true) }

        let frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSHostingView(rootView: SideBar(browser: browser, prefs: prefs).frame(width: 240, height: 600))
        root.sizingOptions = []
        root.frame = frame
        window.contentView = root

        func nameTop() -> CGFloat? {
            ColumnPages.of(browser)?.shown?.headItems.first { if case .privateName = $0.kind { true } else { false } }?.y
        }
        func until(_ done: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(3)
            while !done(), Date() < deadline {
                root.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        // The page in front, its profile not open yet: no grid, no room.
        let bare = SideBar.pinsTop(plated: true)
        try await until { nameTop() == bare }
        // A new window's own start lays the column a few times more: over
        // first, so that none of it stands in for what is tested.
        var syncs = -1, quiet = Date()
        let settled = Date().addingTimeInterval(10)
        while Date().timeIntervalSince(quiet) < 1, Date() < settled {
            if ColumnPages.syncs != syncs { syncs = ColumnPages.syncs; quiet = Date() }
            root.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(SidePlate.pinsHeight(in: browser) == 0)
        try #require(nameTop() == bare)

        // Open: the address is drawn again as the page's state comes in, now
        // with the grid, and nothing else in the window changed.
        ChromiumPrivateProfiles.openedForTest(page.profile, as: space)
        ChromiumColumn.shared.objectWillChange.send()
        let room = SidePlate.pinsHeight(in: browser)
        try #require(room > 0)
        try await until { nameTop() == bare + room }
        #expect(nameTop() == bare + room, "The name stands under the extensions, not behind them")
        #expect(ColumnPages.of(browser)?.shown?.rowsTop == ColumnLayout.lead(browser, pins: 0), "And the rows under the name")
    }
}
