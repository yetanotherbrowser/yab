import Foundation
import SyncKit
import Testing
@testable import Fast

/// A split of three or four, or two stacked, in a space not open since
/// launch: sync carries its first two tabs, and the space's file keeps the
/// rest when an update for it comes before the space is opened again.
@MainActor
@Suite(.serialized)
struct SyncSplitRelaunchTests {
    private let space = UUID()

    private func world(_ body: (Browser) throws -> Void) rethrows {
        let id = UUID(), browser = Browser(windowID: id)
        defer {
            for tab in browser.tabs + browser.parkedTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            try? FileManager.default.removeItem(at: Store.file("session-\(space.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        try body(browser)
    }

    private func entries(_ count: Int, title: String = "T") -> [Session.Entry] {
        (0..<count).map { Session.Entry(url: "https://relaunch.test/\($0)", title: "\(title)\($0)", pin: nil, id: "tab-\($0)") }
    }

    /// Two stacked and four in a grid, as a space's file keeps them.
    private var saved: Session.Shape {
        var stacked = Session.Pair(first: 0, second: 1, share: 0.3)
        stacked.arrangement = "stacked"
        var four = Session.Pair(first: 2, second: 3, share: 0.4)
        four.more = [4, 5]
        four.arrangement = "grid"
        four.cuts = [0.6]
        return Session.Shape(tabs: entries(6), active: 0, pairs: [stacked, four])
    }

    // Quit with the space's splits saved, an update for that space before
    // it is opened again: the file still has both layouts and every pane.
    @Test func anUnopenedSpaceKeepsItsSplitsThroughAnUpdate() {
        world { browser in
            Session.write(now: true, space: space, saved)
            #expect(browser.parked[space] == nil && browser.spaceID != space)
            // What another Mac sends: the same tabs, one renamed, each split
            // as its first two, and a pair of two other tabs that replaces
            // nothing here.
            let incoming = Session.Shape(tabs: entries(6, title: "U"), active: 0,
                                         pairs: [.init(first: 0, second: 1, share: 0.5), .init(first: 2, second: 3, share: 0.5)])
            browser.adopt(incoming, in: space)
            let back = Session.read(space: space)
            #expect(back.tabs.first?.title == "U0")
            #expect(back.pairs?[0].arrangement == "stacked" && back.pairs?[0].share == 0.3)
            #expect(back.pairs?[1].more == [4, 5] && back.pairs?[1].arrangement == "grid" && back.pairs?[1].cuts == [0.6])
            // Opened: the stacked pair and the four, as they were.
            let made = Dictionary(uniqueKeysWithValues: (0..<6).map { ($0, UUID()) })
            let opened = Pair.restore(back.pairs ?? [], made: made)
            #expect(opened.map(\.count) == [2, 4] && opened.map(\.arrangement) == [.stacked, .grid])
        }
    }

    // An incoming pair of other tabs still replaces the split, and a pane
    // it takes is its alone.
    @Test func anIncomingPairOfOtherTabsStillReplacesTheSplit() {
        world { browser in
            Session.write(now: true, space: space, saved)
            browser.adopt(Session.Shape(tabs: entries(6), active: 0, pairs: [.init(first: 1, second: 2, share: 0.5), .init(first: 4, second: 5, share: 0.5)]), in: space)
            let back = Session.read(space: space)
            #expect(back.pairs?.map { [$0.first, $0.second] } == [[1, 2], [4, 5]])
            #expect(back.pairs?.allSatisfy { $0.more == nil && $0.arrangement == nil } == true)
        }
    }

    // Two Macs, each with its own journal. A has a split of four in a space
    // not open there; B gets it through the records sync sends, as any
    // older client would read them: one pair, its first two. (One Mac's
    // Store holds both here, so B opens what it read rather than writing
    // its own file.) B's echo comes back, and A's file still has all four.
    @Test func aSecondMacReadsThePairAndTheFirstKeepsAllFour() throws {
        try world { a in
            var four = Session.Pair(first: 0, second: 1, share: 0.4)
            four.more = [2, 3]
            four.arrangement = "grid"
            four.cuts = [0.6]
            let mine = Session.Shape(tabs: entries(4), active: 0, pairs: [four])
            Session.write(now: true, space: space, mine)

            let sent = SyncShapes.rows([space: mine], orders: [:])
            #expect(sent.pairs.count == 1)
            let record = try #require(sent.pairs["tab-0|tab-1"])
            #expect(Set(record.keys) == ["parent", "share"], "the wire is the two-tab pair it always was")

            let macB = try Journal(path: nil, device: "b")
            try macB.reconcile(SyncShapes.tab, sent.tabs)
            try macB.reconcile(SyncShapes.pair, sent.pairs)
            let atB = SyncShapes.row(space, tabs: macB.all(SyncShapes.tab), folders: [], pairs: macB.all(SyncShapes.pair),
                                     here: Session.Shape(tabs: [], active: 0))
            #expect(atB.pairs?.count == 1 && atB.pairs?[0].more == nil && atB.pairs?[0].arrangement == nil)
            let opened = Pair.restore(atB.pairs ?? [], made: Dictionary(uniqueKeysWithValues: (0..<atB.tabs.count).map { ($0, UUID()) }))
            #expect(opened.count == 1 && opened[0].halves, "B opens the two-tab pair")

            let echo = SyncShapes.rows([space: atB], orders: [:], device: "b")
            let macA = try Journal(path: nil, device: "a")
            try macA.reconcile(SyncShapes.tab, echo.tabs)
            try macA.reconcile(SyncShapes.pair, echo.pairs)
            let back = SyncShapes.row(space, tabs: macA.all(SyncShapes.tab), folders: [], pairs: macA.all(SyncShapes.pair),
                                      here: Session.read(space: space))
            a.adopt(back, in: space)
            let kept = Session.read(space: space)
            #expect(kept.pairs?.count == 1)
            #expect(kept.pairs?[0].more == [2, 3] && kept.pairs?[0].arrangement == "grid" && kept.pairs?[0].cuts == [0.6])
        }
    }

    // A pair record from an older client, two ids and a share, reads as the
    // plain pair it always was, side by side.
    @Test func anOlderClientsPairRecordIsAPlainPair() throws {
        let journal = try Journal(path: nil, device: "old")
        let tabs = SyncShapes.rows([space: Session.Shape(tabs: entries(2), active: 0)], orders: [:]).tabs
        try journal.reconcile(SyncShapes.tab, tabs)
        try journal.reconcile(SyncShapes.pair, ["tab-0|tab-1": ["parent": .string(space.uuidString), "share": .number(0.35)]])
        let row = SyncShapes.row(space, tabs: journal.all(SyncShapes.tab), folders: [], pairs: journal.all(SyncShapes.pair),
                                 here: Session.Shape(tabs: [], active: 0))
        let pair = try #require(row.pairs?.first)
        #expect(pair.more == nil && pair.arrangement == nil && pair.cuts == nil && abs(pair.share - 0.35) < 0.001)
        let opened = Pair.restore([pair], made: [0: UUID(), 1: UUID()])
        #expect(opened.count == 1 && opened[0].halves)
    }

    /// A snapshot Undo Joining puts back: this Mac's own session before it
    /// joined, a split of four in a grid. What the space's file or row has
    /// now, the same first two stacked, gives way to it whole.
    private var snapshot: Session.Shape {
        var four = Session.Pair(first: 0, second: 1, share: 0.4)
        four.more = [2, 3]
        four.arrangement = "grid"
        four.cuts = [0.6]
        return Session.Shape(tabs: entries(4), active: 0, pairs: [four])
    }

    @Test func undoJoiningPutsAnUnopenedSpacesSnapshotBackAsItWas() {
        world { browser in
            var stacked = Session.Pair(first: 0, second: 1, share: 0.3)
            stacked.arrangement = "stacked"
            Session.write(now: true, space: space, Session.Shape(tabs: entries(4), active: 0, pairs: [stacked]))
            browser.adopt(snapshot, in: space, verbatim: true)
            let back = Session.read(space: space).pairs?.first
            #expect(back?.more == [2, 3] && back?.arrangement == "grid" && back?.cuts == [0.6] && back?.share == 0.4)
        }
    }

    @Test func undoJoiningPutsAParkedSpacesSnapshotBackAsItWas() {
        world { browser in
            let tabs = (0..<4).map { at -> Tab in
                let tab = Tab()
                browser.prepare(tab)
                tab.restore(url: URL(string: "https://relaunch.test/\(at)")!, title: "T\(at)")
                return tab
            }
            browser.parked[space] = Parked(tabs: tabs, active: tabs[0].id,
                                           pairs: [Pair(first: tabs[0].id, second: tabs[1].id, share: 0.3, arrangement: .stacked)])
            var shape = snapshot
            shape.tabs = tabs.map { Session.Entry(url: $0.address!.absoluteString, title: $0.title, pin: nil, id: $0.id.uuidString) }
            browser.adopt(shape, in: space, verbatim: true)
            let pair = browser.parked[space]?.pairs.first
            #expect(pair?.ids == tabs.map(\.id) && pair?.arrangement == .grid && pair?.allCuts == [0.4, 0.6])
        }
    }
}
