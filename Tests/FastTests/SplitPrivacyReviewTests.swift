import Foundation
import Testing
@testable import Fast

@MainActor
@Suite(.serialized)
struct SplitPrivacyReviewTests {
    @Test func privateSplitAddressesNeverReachTheSharedFaviconStore() {
        let address = URL(string: "https://unseen.example/private")!
        #expect(SplitAddressIcon(url: address, shy: true).page == nil)
        #expect(SplitAddressIcon(url: address, shy: true, letter: "U").page == nil)
        #expect(SplitAddressIcon(url: address, shy: false).page == address)
    }

    @Test func privateSplitTitlesAreNeverTidyCandidates() {
        let tab = Fast.Tab(shy: true)
        defer { tab.close() }
        tab.restore(url: URL(string: "https://private.example/secret")!, title: "A private note with a very long sensitive title")
        tab.kept = true
        #expect(ShortNames.shared.name(for: tab, inSplit: true) == nil)
        #expect(!ShortNames.shared.stand("Secret", for: tab))
    }

    @Test func undoCloseKeepsSplitName() {
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        let tabs = (0..<3).map { index -> Fast.Tab in
            let tab = Fast.Tab()
            browser.prepare(tab)
            tab.restore(url: URL(string: "https://example.com/\(index)")!, title: "Page \(index)")
            return tab
        }
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        browser.pairs = [Pair(first: tabs[0].id, second: tabs[1].id, more: [tabs[2].id], name: "Research")]
        browser.close(tabs)
        browser.reopen()
        #expect(browser.pairs.first?.name == "Research")
        #expect(browser.pairs.first?.members.count == 3)
    }
}
