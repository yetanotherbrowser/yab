import Foundation
import Testing
@testable import Fast

/// ⌘W on a pinned or kept tab in Split View (register #443): its page is
/// put down and the pin or the kept row stays, never taken away; the other
/// half has the window alone, as Arc's ⌘W on a pinned tab in a split.
@MainActor
struct SplitPinCloseTests {
    private func window() -> (Browser, UUID) {
        let id = UUID()
        let browser = Browser(windowID: id)
        browser.splitBook.place = CGRect(x: 0, y: 0, width: 1400, height: 900)
        return (browser, id)
    }

    private func forget(_ id: UUID) {
        try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
    }

    private func settle(_ browser: Browser) async throws {
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(30))
            browser.settleNow()
        }
    }

    private let held = URL(string: "https://example.test/held")!
    private let page = URL(string: "https://example.test/page")!

    @Test(arguments: [0, 1, 2])
    func draggingAnyPanePinsTheWholeSplitAndCmdWClosesIt(pane: Int) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let a = browser.open(held, foreground: true)
        let b = browser.open(page, foreground: false)
        let c = browser.open(URL(string: "https://example.test/third")!, foreground: false)
        browser.split(b, with: a)
        browser.split(c, with: a)
        try await settle(browser)
        let split = try #require(browser.pair(of: a.id))
        let pages = [a, b, c]
        #expect(browser.pinDraggedSplit(pages[pane], cell: 0))
        #expect(pages.allSatisfy { $0.pin != nil })
        #expect(browser.pinPair(of: a.id)?.members == split.members)
        browser.select(pages[pane])
        browser.shut([pages[pane]], byKey: true)
        try await settle(browser)
        #expect(pages.allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: a.id)?.members == split.members)
        #expect(browser.active === landing)
    }

    @Test func cmdWOnAPinnedSplitPutsDownEveryPane() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let a = browser.open(held, foreground: true)
        let b = browser.open(page, foreground: false)
        let c = browser.open(URL(string: "https://example.test/third")!, foreground: false)
        browser.split(b, with: a)
        browser.split(c, with: a)
        try await settle(browser)
        let split = try #require(browser.pair(of: a.id))
        browser.pinPair(split)
        browser.select(a)
        browser.shut([a], byKey: true)
        try await settle(browser)
        #expect([a, b, c].allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: a.id)?.members == split.members)
        #expect(browser.active === landing)
    }

    @Test func addingToPinnedSplitKeepsNewPanePinned() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let first = browser.open(held, foreground: true)
        let second = browser.open(page, foreground: false)
        browser.split(second, with: first)
        try await settle(browser)
        browser.pinPair(try #require(browser.pair(of: first.id)))

        let added = browser.open(URL(string: "https://example.test/added")!, foreground: false)
        browser.split(added, with: first)
        try await settle(browser)

        let pinned = try #require(browser.pinPair(of: first.id))
        #expect(pinned.members.count == 3)
        #expect(pinned.contains(added.id))
        #expect(added.pin != nil)
    }

    @Test func addingToPinnedShelfKeepsNewPaneParkedAndDoesNotTakeFocus() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let first = browser.open(held, foreground: true)
        let second = browser.open(page, foreground: false)
        browser.split(second, with: first)
        try await settle(browser)
        browser.pinPair(try #require(browser.pair(of: first.id)))
        browser.select(first)
        try await settle(browser)
        let focused = browser.activeID

        let added = browser.open(URL(string: "https://example.test/added-to-shelf")!, foreground: false)
        browser.dropSplit(added, .park(0))
        try await settle(browser)

        let pinned = try #require(browser.pinPair(of: first.id))
        #expect(pinned.members.count == 3)
        #expect(pinned.resting.contains(added.id))
        #expect(pinned.visible.count == 2)
        #expect(added.pin != nil)
        #expect(browser.activeID == focused)
    }

    @Test func addingToPinnedSplitWakesPanesPutDownEarlier() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let first = browser.open(held, foreground: true)
        let second = browser.open(page, foreground: false)
        browser.split(second, with: first)
        try await settle(browser)
        browser.pinPair(try #require(browser.pair(of: first.id)))
        first.restore(url: held, title: "Held")
        first.pairRest = true
        browser.select(second)

        let added = browser.open(URL(string: "https://example.test/added")!, foreground: false)
        browser.split(added, with: second)

        #expect(!first.asleep)
        #expect(!first.pairRest)
    }

    @Test func replacingPaneInPinnedSplitKeepsFavoriteMembership() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let first = browser.open(held, foreground: true)
        let replaced = browser.open(page, foreground: false)
        browser.split(replaced, with: first)
        try await settle(browser)
        browser.pinPair(try #require(browser.pair(of: first.id)))

        let added = browser.open(URL(string: "https://example.test/replacement")!, foreground: false)
        browser.split(added, with: first, replacingOther: true)

        let pinned = try #require(browser.pinPair(of: first.id))
        #expect(pinned.members.count == 2)
        #expect(pinned.contains(added.id))
        #expect(added.pin != nil)
        #expect(replaced.pin != nil)
        #expect(browser.pair(of: replaced.id) == nil)
    }

    @Test func replacingPinnedPaneWithKeptTabUsesPinnedCopy() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let first = browser.open(held, foreground: true)
        let replaced = browser.open(page, foreground: false)
        browser.split(replaced, with: first)
        try await settle(browser)
        browser.pinPair(try #require(browser.pair(of: first.id)))

        let kept = browser.open(URL(string: "https://example.test/kept")!, foreground: false)
        kept.kept = true
        browser.split(kept, with: first, replacingOther: true)

        let pinned = try #require(browser.pinPair(of: first.id))
        let copyID = try #require(pinned.members.first { $0 != first.id })
        let copy = try #require(browser.tab(id: copyID))
        #expect(copy.id != kept.id)
        #expect(copy.pin != nil)
        #expect(kept.kept)
        #expect(browser.pair(of: kept.id) == nil)
        #expect(replaced.pin != nil)
        #expect(browser.pair(of: replaced.id) == nil)
    }

    /// Keyboard close acts on the focused pinned split even if the caller's
    /// selection contains only part of its panes. This is the failure mode
    /// that made a 3+ pane split close one pane at a time.
    @Test(arguments: [0, 1, 2])
    func cmdWOnAnyPinnedPaneClosesAndRestoresTheWholeSplitWithPartialSelection(focusedPane: Int) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let a = browser.open(held, foreground: true)
        let b = browser.open(page, foreground: false)
        let c = browser.open(URL(string: "https://example.test/third")!, foreground: false)
        let pages = [a, b, c]
        browser.split(b, with: a)
        browser.split(c, with: a)
        try await settle(browser)
        let split = try #require(browser.pair(of: a.id))
        browser.pinPair(split)

        let focused = pages[focusedPane]
        browser.select(focused)
        let partialSelection = [focused, pages[(focusedPane + 1) % pages.count]]
        browser.shut(partialSelection, byKey: true)
        try await settle(browser)

        #expect(pages.allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: focused.id)?.members == split.members)
        #expect(browser.active === landing)

        browser.select(focused)
        try await settle(browser)
        #expect(pages.allSatisfy { $0.pin != nil && !$0.asleep })
        #expect(browser.pair(of: focused.id)?.members == split.members)
    }

    /// The sidebar pin command receives the current picked tabs, which may
    /// include all three panes. Keep the extra member through the pin file,
    /// then exercise the exact ⌘W selection route used by the key handler.
    @Test(arguments: [0, 1, 2])
    func pinPickedThreePaneSplitThenCmdWClosesWholeGroup(focusedPane: Int) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let pages = [
            browser.open(held, foreground: true),
            browser.open(page, foreground: false),
            browser.open(URL(string: "https://example.test/third")!, foreground: false),
        ]
        browser.split(pages[1], with: pages[0])
        browser.split(pages[2], with: pages[0])
        try await settle(browser)
        let original = try #require(browser.pair(of: pages[0].id))
        browser.select(pages[focusedPane])

        browser.pin(pages)
        try await settle(browser)
        let pinned = try #require(browser.pinPair(of: pages[focusedPane].id))
        #expect(pinned.members == original.members)
        #expect(pages.allSatisfy { $0.pin != nil })
        let saved = Session.read(space: browser.spaceID, window: id)
        let written = try #require(saved.pairs?.first)
        #expect(written.more?.count == 1)

        browser.shut(browser.chosen, byKey: true)
        try await settle(browser)
        #expect(pages.allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: pages[focusedPane].id)?.members == original.members)
        #expect(browser.active === landing)
    }

    /// A close reaching Browser.close directly must still put down the
    /// entire 3+ pane pin. This is the fallback path that previously parked
    /// one pane at a time until only two members remained.
    @Test(arguments: [0, 1, 2])
    func directCloseOnAnyPinnedThreePaneMemberPutsDownWholeGroup(focusedPane: Int) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let pages = [
            browser.open(held, foreground: true),
            browser.open(page, foreground: false),
            browser.open(URL(string: "https://example.test/third")!, foreground: false),
        ]
        browser.split(pages[1], with: pages[0])
        browser.split(pages[2], with: pages[0])
        try await settle(browser)
        let original = try #require(browser.pair(of: pages[0].id))
        browser.pinPair(original)
        browser.select(pages[focusedPane])

        browser.close(pages[focusedPane])
        try await settle(browser)

        #expect(pages.allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: pages[focusedPane].id)?.members == original.members)
        #expect(browser.active === landing)
    }

    /// The close path must count every member, including a pane on the
    /// minimized shelf. Only two visible panes used to take the legacy
    /// two-pane branch and drop the third member from the stored pin.
    @Test func initiallyPinningAndClosingSplitWithParkedThirdPaneKeepsAllMembers() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let pages = [
            browser.open(held, foreground: true),
            browser.open(page, foreground: false),
            browser.open(URL(string: "https://example.test/third")!, foreground: false),
        ]
        browser.split(pages[1], with: pages[0])
        browser.split(pages[2], with: pages[0])
        try await settle(browser)
        let original = try #require(browser.pair(of: pages[0].id))
        #expect(original.members.count == 3)
        #expect(browser.setPaneParked(pages[2].id, parked: true))
        #expect(browser.pair(of: pages[0].id)?.visible.count == 2)

        browser.pin(pages[0])
        try await settle(browser)
        #expect(browser.pinPair(of: pages[0].id)?.members == original.members)
        browser.select(pages[0])
        browser.close(pages[0])
        try await settle(browser)

        #expect(pages.allSatisfy { $0.pin != nil && $0.asleep })
        #expect(browser.pinPair(of: pages[0].id)?.members == original.members)
        #expect(browser.active === landing)

        browser.select(pages[0])
        try await settle(browser)
        #expect(pages.allSatisfy { $0.pin != nil })
        #expect(browser.pair(of: pages[0].id)?.members == original.members)
    }

    @Test func cmdWOnASidebarPinnedSplitPutsDownEveryPane() async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let landing = browser.open(URL(string: "https://example.test/landing")!, foreground: false)
        let a = browser.open(held, foreground: true)
        let b = browser.open(page, foreground: false)
        let c = browser.open(URL(string: "https://example.test/third")!, foreground: false)
        browser.split(b, with: a)
        browser.split(c, with: a)
        try await settle(browser)
        let split = try #require(browser.pair(of: a.id))
        browser.keepTabs([a])
        #expect([a, b, c].allSatisfy { $0.kept })
        browser.select(a)
        browser.shut([a], byKey: true)
        try await settle(browser)
        #expect([a, b, c].allSatisfy { $0.kept && $0.asleep })
        #expect(browser.storedSplit(of: a.id)?.members == split.members)
        #expect(browser.active === landing)
    }

    /// A pin or kept tab in a pair itself, as Arc's splits brought in make
    /// one (SpaceImport.adopt) and older sessions hold: ⌘W puts it down,
    /// out of the pair, and the other half has the width.
    private func heldInPair(_ browser: Browser, kept: Bool) -> (held: Tab, other: Tab) {
        let tab = browser.open(held, foreground: false)
        if kept { browser.keepTabs([tab]) } else { browser.pin(tab) }
        let other = browser.open(page, foreground: true)
        browser.pairs.append(Pair(first: tab.id, second: other.id, share: 0.5))
        browser.select(tab)
        return (tab, other)
    }

    @Test(arguments: [false, true])
    func cmdWOnAHeldHalfPutsItDown(kept: Bool) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let (tab, other) = heldInPair(browser, kept: kept)
        #expect(browser.pair(of: tab.id) != nil && browser.active === tab)
        browser.shut([tab], byKey: true)
        try await settle(browser)
        #expect(browser.tabs.contains { $0 === tab })
        #expect(kept ? tab.kept : tab.pin != nil)
        #expect(tab.asleep)
        #expect(browser.pair(of: tab.id) == nil)
        #expect(browser.tabs.contains { $0 === other })
        #expect(browser.active === other && browser.stagePair == nil)
    }

    /// ⌘W on the half of today's leaves the pin or kept tab where it is.
    @Test(arguments: [false, true])
    func cmdWOnTheOtherHalfLeavesTheHeldOne(kept: Bool) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let (tab, other) = heldInPair(browser, kept: kept)
        browser.focus(other)
        browser.shut([other], byKey: true)
        try await settle(browser)
        #expect(browser.tabs.contains { $0 === tab } && (kept ? tab.kept : tab.pin != nil))
        #expect(!browser.tabs.contains { $0 === other })
        #expect(browser.pairs.isEmpty)
    }

    /// A pair kept whole, above the line (Arc's pinned split): ⌘W on a half
    /// puts both down, they stay a pair and kept, and you land off them.
    @Test(arguments: [false, true])
    func cmdWOnAKeptPairPutsBothDown(closingFocusedHalf: Bool) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let loose = browser.open(URL(string: "https://example.test/loose")!, foreground: false)
        let left = browser.open(held, foreground: true)
        let right = browser.open(page, foreground: false)
        browser.split(right, with: left)
        try await settle(browser)
        browser.keepTabs([left])
        #expect(left.kept && right.kept && browser.pair(of: left.id) != nil)
        browser.select(left)
        browser.focus(right)
        browser.shut([closingFocusedHalf ? right : left], byKey: true)
        try await settle(browser)
        #expect(left.kept && right.kept)
        #expect(left.asleep && right.asleep)
        #expect(browser.pair(of: left.id)?.contains(right.id) == true)
        #expect(browser.active === loose && browser.stagePair == nil)
    }

    /// A pin or kept tab carried beside a page: ⌘W on its copy closes the
    /// copy, the pin or kept row stays, the page has the width.
    @Test(arguments: [false, true])
    func cmdWOnACopyKeepsTheHeldTab(kept: Bool) async throws {
        let (browser, id) = window()
        defer { forget(id) }
        let tab = browser.open(held, foreground: false)
        if kept { browser.keepTabs([tab]) } else { browser.pin(tab) }
        let current = browser.open(page, foreground: true)
        browser.split(tab, with: current)
        let pair = try #require(browser.pair(of: current.id))
        let copy = try #require(browser.tab(id: pair.other(than: current.id)))
        #expect(copy !== tab)
        browser.focus(copy)
        browser.shut([copy], byKey: true)
        try await settle(browser)
        #expect(browser.tabs.contains { $0 === tab } && (kept ? tab.kept : tab.pin != nil))
        #expect(!browser.tabs.contains { $0 === copy })
        #expect(browser.active === current && browser.pairs.isEmpty)
    }
}
