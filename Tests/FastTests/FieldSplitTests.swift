import AppKit
import Foundation
import Testing
@testable import Fast

/// ⌥↩ and ⌥-click in ⌘T's and ⌘L's field put the place in Split View
/// beside the page in front, as Arc's command bar does (feedback #323).
@MainActor
@Suite(.serialized)
struct FieldSplitTests {
    private func window(width: CGFloat = 1400) -> (Browser, UUID) {
        let id = UUID()
        let browser = Browser(windowID: id)
        browser.splitBook.place = CGRect(x: 0, y: 0, width: width, height: 900)
        return (browser, id)
    }

    private func forget(_ browser: Browser, _ id: UUID) {
        for tab in browser.tabs + browser.parkedTabs { tab.close() }
        try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
    }

    private func url(_ path: String) -> URL { URL(string: "https://example.test/\(path)")! }

    /// ⌥ alone is Split View; ⌘ still decides with it held.
    @Test func optionAsksForSplit() {
        #expect(Browser.way(for: [.option]) == .split)
        #expect(Browser.way(for: []) == .here)
        #expect(Browser.way(for: [.command]) == .behind)
        #expect(Browser.way(for: [.command, .shift]) == .ahead)
    }

    @Test func optionReturnOpensBesideThePage() async throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        browser.newTab()
        browser.typed = "https://example.test/beside"
        browser.submitAlternate()
        for _ in 0..<100 where browser.pair(of: page.id) == nil { try await Task.sleep(for: .milliseconds(50)) }
        let pair = try #require(browser.pair(of: page.id))
        let beside = try #require(browser.tab(id: pair.other(than: page.id)))
        #expect(beside.address == url("beside"))
        #expect(pair.first == page.id)
        #expect(browser.tabs.count == 2 && !browser.fieldShowing)
    }

    /// In a pair already, the other half closes and can be reopened.
    @Test func optionReturnInAPairReplacesTheOtherHalf() async throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        let old = browser.open(url("old"), foreground: false)
        browser.split(old, with: page)
        browser.settleNow()
        #expect(browser.pair(of: page.id) != nil)
        browser.select(page)
        browser.newTab()
        browser.typed = "https://example.test/new"
        browser.submitAlternate()
        for _ in 0..<100 where browser.pair(of: page.id)?.contains(old.id) == true { try await Task.sleep(for: .milliseconds(50)) }
        let pair = try #require(browser.pair(of: page.id))
        #expect(browser.tab(id: pair.other(than: page.id))?.address == url("new"))
        #expect(browser.pairs.count == 1)
        #expect(!browser.tabs.contains { $0 === old } && browser.pair(of: old.id) == nil)
        browser.reopen()
        #expect(browser.active?.address == url("old"))
    }

    /// An open tab's row, ⌥-clicked: that tab goes beside, no copy made.
    @Test func optionOnAnOpenTabPutsItBeside() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let other = browser.open(url("other"), foreground: true)
        let page = browser.open(url("page"), foreground: true)
        browser.newTab()
        browser.take(Suggestion(key: other.label, title: "", url: other.address, kind: .open, tab: other.id), .split)
        #expect(browser.pair(of: page.id)?.contains(other.id) == true)
        #expect(browser.tabs.count == 2 && !browser.fieldShowing)
    }

    @Test func sidebarOptionClickAddsToAnExistingSplit() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        let second = browser.open(url("second"), foreground: false)
        let third = browser.open(url("third"), foreground: false)
        browser.split(second, with: page)
        browser.settleNow()
        browser.select(page)
        browser.splitClick(third)
        browser.settleNow()
        let pair = try #require(browser.pair(of: page.id))
        #expect(Set(pair.visible) == Set([page.id, second.id, third.id]))
    }

    @Test func optionOnAnOpenTabReplacesTheLeftPaneAndKeepsItsWidth() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let old = browser.open(url("old"), foreground: false)
        let page = browser.open(url("page"), foreground: true)
        let other = browser.open(url("other"), foreground: false)
        browser.lay([old, page, other])
        browser.pairs = [Pair(first: old.id, second: page.id, share: 0.4, name: "Work", sizes: [old.id: 0.8, page.id: 1.2])]
        browser.newTab()
        browser.take(Suggestion(key: other.label, title: "", url: other.address, kind: .open, tab: other.id), .split)
        let pair = try #require(browser.pair(of: page.id))
        #expect(pair.members == [other.id, page.id])
        #expect(pair.name == "Work" && pair.sizes == [other.id: 0.8, page.id: 1.2])
        #expect(browser.tabs.map(\.id) == [other.id, page.id])
    }

    @Test func addPickerStillAddsAThirdPane() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        let old = browser.open(url("old"), foreground: false)
        browser.split(old, with: page)
        browser.settleNow()
        #expect(browser.splitOpen(url("added"), beside: page))
        let pair = try #require(browser.pair(of: page.id))
        #expect(pair.members.count == 3 && pair.contains(old.id))
        #expect(browser.active?.address == url("added"))
    }

    @Test func optionReturnFromAddressReplacesTheOtherVisiblePane() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        let old = browser.open(url("old"), foreground: false)
        browser.split(old, with: page)
        browser.settleNow()
        browser.select(page)
        browser.edit()
        browser.typed = "https://example.test/replacement"
        browser.submitAlternate()
        browser.settleNow()
        let pair = try #require(browser.pair(of: page.id))
        #expect(pair.members.count == 2)
        #expect(pair.contains(browser.activeID))
        #expect(browser.active?.address == url("replacement"))
        #expect(browser.pair(of: old.id) == nil)
        #expect(!browser.tabs.contains { $0 === old })
    }

    @Test func optionReturnAddsWithoutReplacingInLargerSplits() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        let pages = (0..<4).map { browser.open(url("p\($0)"), foreground: false) }
        browser.lay(pages)
        browser.activeID = pages[0].id
        browser.pairs = [Pair(first: pages[0].id, second: pages[1].id, minimized: pages[2].id,
                              more: [pages[2].id], sizes: [pages[0].id: 1, pages[1].id: 2, pages[2].id: 3])]
        browser.edit()
        browser.typed = "https://example.test/replacement"
        browser.submitAlternate()
        browser.settleNow()
        let pair = try #require(browser.pair(of: pages[0].id))
        #expect(pair.visible.count == 3 && pair.visible.contains(pages[0].id) && pair.visible.contains(pages[1].id))
        #expect(pair.resting == [pages[2].id] && pair.sizes?[pages[1].id] == 2)
        #expect(browser.tabs.count == 5)
    }

    /// No room for a pair: a tab of its own in front, as Return would.
    @Test func tooNarrowOpensATab() async throws {
        let (browser, id) = window(width: 300)
        defer { forget(browser, id) }
        let page = browser.open(url("page"), foreground: true)
        browser.newTab()
        browser.typed = "https://example.test/narrow"
        browser.submitAlternate()
        for _ in 0..<100 where browser.tabs.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(browser.pairs.isEmpty)
        #expect(browser.tabs.count == 2 && browser.active !== page)
        #expect(browser.active?.address == url("narrow"))
    }

    /// ⌘K's list says so, with ⌥↩ beside it.
    @Test func actionsListSplitView() throws {
        let (browser, id) = window()
        defer { forget(browser, id) }
        _ = browser.open(url("page"), foreground: true)
        #expect(browser.splitsBeside)
        let (narrow, other) = window(width: 300)
        defer { forget(narrow, other) }
        _ = narrow.open(url("page"), foreground: true)
        #expect(!narrow.splitsBeside)
    }
}
