import Foundation
import Testing
@testable import Fast

struct WindowSessionsTests {
    private func entry(_ url: String) -> Session.Entry {
        Session.Entry(url: url, title: url, pin: nil, name: nil, seen: nil)
    }

    @MainActor @Test func freshStartDoesNotReopenPreviousWindows() {
        let previous = [UUID(), UUID()]
        var run = SessionStartRun()
        #expect(run.capture(.restore) == .restore)
        #expect(run.capture(.fresh) == .restore)
        #expect(BrowserWindows.windowsToRestore(previous, sessionStart: .fresh).isEmpty)
        #expect(BrowserWindows.windowsToRestore(previous, sessionStart: .restore) == previous)
        #expect(BrowserWindows.openWindowsAfterFreshStart([BrowserWindows.primaryID] + previous) == [BrowserWindows.primaryID])
        #expect(BrowserWindows.openWindowsAfterFreshStart(previous).isEmpty)
    }

    @MainActor @Test func freshStartKeepsCurrentRunTabsSharedFromAnotherWindow() throws {
        let space = UUID(), window = UUID(), source = UUID()
        defer {
            Session.erase(space: space)
            try? FileManager.default.removeItem(at: Store.file("session-window-\(window.uuidString)-\(space.uuidString).json"))
            try? FileManager.default.removeItem(at: Store.file("session-window-\(source.uuidString)-\(space.uuidString).json"))
        }
        _ = Session.read(space: space)
        _ = Session.read(space: space, window: window)
        _ = Session.read(space: space, window: source)
        var shared = entry("https://example.com/shared-current-run")
        shared.id = UUID().uuidString
        Session.write(now: true, space: space, window: source, .init(tabs: [shared], active: 0))
        Session.write(now: true, space: space, window: window, .init(tabs: [], active: 0))

        let ownIDs = Session.currentRunTabIDs(space: space, window: window)
        let allIDs = Session.currentRunTabIDs(space: space, window: window, including: [source])
        let fresh = Session.Shape(tabs: [shared], active: 0).startingFresh(preserving: allIDs)

        #expect(!ownIDs.contains(shared.id!))
        #expect(allIDs.contains(shared.id!))
        #expect(fresh.tabs.map(\.id) == [shared.id])
    }

    @Test func freshStartKeepsPinsKeptAndCurrentRunTabsAndRemapsTheirPairs() {
        var pinned = entry("https://example.com/pinned")
        pinned.pin = "P"
        var kept = entry("https://example.com/kept")
        kept.kept = true
        let ordinaryA = entry("https://example.com/a")
        var currentRun = entry("https://example.com/current-run")
        let currentRunID = UUID().uuidString
        currentRun.id = currentRunID
        let ordinaryB = entry("https://example.com/b")
        let saved = Session.Shape(tabs: [ordinaryA, pinned, kept, currentRun, ordinaryB], active: 3,
                                  pairs: [
                                    Session.Pair(first: 0, second: 1, share: 0.5),
                                    Session.Pair(first: 1, second: 2, share: 0.4),
                                    Session.Pair(first: 2, second: 3, share: 0.3)
                                  ])

        let fresh = saved.startingFresh(preserving: [currentRunID])

        #expect(fresh.tabs.map(\.url) == [pinned.url, kept.url, currentRun.url])
        #expect(fresh.front == 2)
        #expect(fresh.pairs?.map(\.first) == [0, 1])
        #expect(fresh.pairs?.map(\.second) == [1, 2])
        #expect(fresh.pairs?.map(\.share) == [0.4, 0.3])
    }

    @MainActor @Test func freshStartAppliesToOtherWindowRowsAndKeepsTabsOpenedThisRun() throws {
        let space = UUID(), window = UUID()
        let file = Store.file("session-window-\(window.uuidString)-\(space.uuidString).json")
        let savedSetting = Store.settings.object(forKey: SessionStart.key)
        defer {
            if let savedSetting { Store.settings.set(savedSetting, forKey: SessionStart.key) }
            else { Store.settings.removeObject(forKey: SessionStart.key) }
            Session.erase(space: space)
        }

        var previous = entry("https://example.com/previous")
        previous.id = UUID().uuidString
        var pinned = entry("https://example.com/pinned")
        pinned.pin = "P"
        pinned.id = UUID().uuidString
        let previousShape = Session.Shape(tabs: [previous, pinned], active: 0)
        try JSONEncoder().encode(previousShape).write(to: file, options: .atomic)

        let browser = Browser(windowID: window)
        browser.prefs.sessionStart = .fresh
        let firstLoad = browser.loadRow(space)
        #expect(firstLoad.tabs.count == 1)
        #expect(firstLoad.tabs.first?.pin == "P")

        var openedThisRun = entry("https://example.com/current-run")
        openedThisRun.id = UUID().uuidString
        Session.write(now: true, space: space, window: window,
                      .init(tabs: [previous, pinned, openedThisRun], active: 2))

        let reloaded = browser.loadRow(space)
        #expect(reloaded.tabs.compactMap { $0.pending?.absoluteString ?? $0.address?.absoluteString } == [pinned.url, openedThisRun.url])
        #expect(reloaded.active != nil)
    }

    @Test func windowsKeepIndependentTabsAndSelection() {
        let first = UUID(), second = UUID()
        defer {
            try? FileManager.default.removeItem(at: Store.file("session-window-\(first.uuidString).json"))
            try? FileManager.default.removeItem(at: Store.file("session-window-\(second.uuidString).json"))
        }
        Session.write(now: true, space: Space.firstID, window: first,
                      .init(tabs: [entry("https://example.com/a"), entry("https://example.com/b")], active: 1))
        Session.write(now: true, space: Space.firstID, window: second,
                      .init(tabs: [entry("https://example.org/")], active: 0))

        let a = Session.read(space: Space.firstID, window: first)
        let b = Session.read(space: Space.firstID, window: second)
        #expect(a.tabs.map(\.url) == ["https://example.com/a", "https://example.com/b"])
        #expect(a.active == 1)
        #expect(b.tabs.map(\.url) == ["https://example.org/"])
        #expect(b.active == 0)
    }

    @Test func deletingSpaceRemovesItsSessionsFromEveryWindow() {
        let space = UUID(), first = UUID(), second = UUID()
        let urls = [first, second].map { Store.file("session-window-\($0.uuidString)-\(space.uuidString).json") }
        Session.write(now: true, space: space, window: first,
                      .init(tabs: [entry("https://example.com/")], active: 0))
        Session.write(now: true, space: space, window: second,
                      .init(tabs: [entry("https://example.org/")], active: 0))
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        Session.erase(space: space)
        #expect(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @MainActor @Test func movingOnlyTabLeavesNoTabInFront() {
        let id = UUID()
        defer { try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json")) }
        let browser = Browser(windowID: id)
        let moved = browser.open(URL(string: "about:blank")!, foreground: true)

        browser.moveOut(moved)

        #expect(browser.tabs.isEmpty)
        #expect(browser.active == nil)
        #expect(browser.chosen.isEmpty)
        #expect(browser.fieldShowing && browser.fresh)
    }

    @MainActor @Test func liveTabHasOneWindowOwnerAfterMove() {
        let firstID = UUID(), secondID = UUID()
        defer {
            try? FileManager.default.removeItem(at: Store.file("session-window-\(firstID.uuidString).json"))
            try? FileManager.default.removeItem(at: Store.file("session-window-\(secondID.uuidString).json"))
        }
        let first = Browser(windowID: firstID)
        let second = Browser(windowID: secondID)
        let moved = first.open(URL(string: "about:blank")!, foreground: true)
        let page = moved.page
        let watches = moved.browserWatches.count
        #expect(watches > 0)

        first.moveOut(moved)
        second.moveIn(moved)

        #expect(!first.tabs.contains { $0 === moved })
        #expect(second.tabs.filter { $0 === moved }.count == 1)
        #expect(second.active === moved)
        #expect(moved.delegate === second)
        #expect(moved.browserWatches.count == watches)
        #expect(moved.builtPage === page && page.stateEvents === moved)

        second.moveOut(moved)
        first.moveIn(moved)
        #expect(first.active === moved)
        #expect(!second.tabs.contains { $0 === moved })
        #expect(moved.delegate === first)
        #expect(moved.browserWatches.count == watches)
        #expect(moved.builtPage === page && page.stateEvents === moved)
    }
}
