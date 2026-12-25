import Foundation
import Testing
@testable import Fast

@MainActor
@Suite(.serialized)
struct SplitActionsReviewTests {
    private func withBrowser(_ body: (Browser) throws -> Void) rethrows {
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        try body(browser)
    }

    @Test func navigatingFromNoteKeepsDocument() throws {
        try withBrowser { browser in
            let tab = try #require(browser.newNote(markdown: "Important note"))
            let note = try #require(tab.note)
            let url = URL(string: "https://example.com/destination")!
            tab.go(to: url)
            #expect(tab.note === note)
            #expect(note.saved.contains("Important note"))
            #expect(browser.tabs.contains { $0 !== tab && $0.address == url })
        }
    }

    @Test func addressReplacesNoteInPlaceAndUndoRestoresIt() throws {
        try withBrowser { browser in
            let tab = try #require(browser.newNote(markdown: "# Important\n\n**Text**"))
            browser.activeID = tab.id
            browser.edit()
            browser.typed = "https://example.com/destination"
            browser.submit()
            #expect(browser.active?.id == tab.id)
            #expect(browser.active?.note == nil)
            #expect(browser.active?.address == URL(string: "https://example.com/destination"))
            #expect(browser.tabs.count == 1)
            browser.reopen()
            #expect(browser.active?.note?.text.contains("Important") == true)
        }
    }

    @Test func duplicateCopiesNoteInSingleAndGroupActions() throws {
        try withBrowser { browser in
            let note = try #require(browser.newNote(markdown: "First line\n\nSecond line"))
            browser.duplicate(note)
            let single = try #require(browser.tabs.first { $0 !== note && $0.note != nil })
            #expect(single.note !== note.note)
            #expect(single.note?.saved == note.note?.saved)
            let before = Set(browser.tabs.map(\.id))
            browser.duplicate([note, single])
            let copies = browser.tabs.filter { !before.contains($0.id) }
            #expect(copies.count == 2)
            #expect(copies.allSatisfy { $0.note?.saved == note.note?.saved })
        }
    }

    @Test(arguments: [true, false])
    func leavingTheLastVisiblePaneRestoresOnlyTheMostRecentlyParkedPane(inFront: Bool) throws {
        try withBrowser { browser in
            let first = try #require(browser.newNote(markdown: "First"))
            let second = try #require(browser.newNote(markdown: "Second"))
            let third = try #require(browser.newNote(markdown: "Third"))
            let other = try #require(browser.newNote(markdown: "Unrelated"))
            browser.lay([first, second, third, other])
            browser.activeID = inFront ? first.id : other.id
            browser.pairs = [Pair(first: first.id, second: second.id, minimized: second.id,
                                  more: [third.id], parked: [third.id])]
            browser.leaveSplit(first.id)
            #expect(browser.pair(of: first.id) == nil)
            #expect(browser.pairs.first?.visible == [third.id])
            #expect(browser.pairs.first?.resting == [second.id])
            #expect(browser.activeID == (inFront ? third.id : other.id))
            #expect(browser.tab(id: first.id) === first)
        }
    }

    @Test func nativeSeparationWaitsForTheShelfAndKeepsCopiesOpen() throws {
        try withBrowser { browser in
            let source = try #require(browser.newNote(markdown: "Original"))
            let copy = try #require(browser.newNote(markdown: "Edited copy"))
            let page = try #require(browser.newNote(markdown: "Page"))
            browser.lay([source, copy, page])
            browser.activeID = copy.id
            copy.carriedFrom = source.id
            copy.carriedPage = source.address
            let pair = Pair(first: copy.id, second: page.id)
            browser.pairs = [pair]
            browser.pendingPane = page.id
            #expect(!browser.separateSplit(containing: copy.id))
            #expect(browser.pairs == [pair] && copy.carriedFrom == source.id)
            browser.pendingPane = nil
            #expect(browser.separateSplit(containing: copy.id))
            #expect(browser.pairs.isEmpty && browser.activeID == copy.id)
            #expect(copy.carriedFrom == nil && copy.carriedPage == nil)
            browser.dropCarried([copy.id])
            #expect(browser.tab(id: copy.id)?.note?.saved == "Edited copy")
            #expect(browser.tab(id: source.id)?.note?.saved == "Original")
        }
    }

    @Test func duplicateSplitIncludesEveryPaneAndShelfState() throws {
        try withBrowser { browser in
            let tabs = (0..<3).map { index -> Fast.Tab in
                let tab = Fast.Tab()
                browser.prepare(tab)
                tab.restore(url: URL(string: "https://example.com/\(index)")!, title: "Page \(index)")
                return tab
            }
            browser.lay(tabs)
            browser.activeID = tabs[0].id
            let pair = Pair(first: tabs[0].id, second: tabs[1].id, minimized: tabs[2].id, more: [tabs[2].id], name: "Research")
            browser.pairs = [pair]
            browser.duplicateSplit(pair)
            let copy = try #require(browser.pairs.last)
            #expect(copy.members.count == 3)
            #expect(copy.resting.count == 1)
            #expect(copy.name == "Research")
            #expect(Set(copy.members).isDisjoint(with: Set(pair.members)))
        }
    }


}
