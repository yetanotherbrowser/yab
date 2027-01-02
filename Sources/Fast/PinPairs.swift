import AppKit

// A pair pinned as one (feedback #267, register row 380): Dia's pinned
// split, as the concept's variant A draws it
// (https://claude.ai/artifact/SfcVqpKa3X5GvRt26UqTas).
//
// Both halves are pins, and the pair between them is a pair like any
// other: in `pairs`, in the session by where each stands, the share with
// it. The grid draws the two as one square, both marks with a hairline
// between them (PinSquare's `mate`), so the second takes no cell of its
// own. A click on the square puts the first in front, and the pair being
// its pair, both halves are on screen at once, at the share they had.
//
// What Dia does differently, on purpose: Dia's square wears a split glyph,
// ours the two sites' marks; and in Dia one half's cross ends the pinned
// split for good, where here it only puts that half down (`pairRest`): its
// mark dims, the other half has the width, and the next click on the
// square brings the two back. Separate is the way to make two pins of it,
// Unpin Pair the way back to Today, as a pair row.

extension Browser {
    /// The field's Pin Tab acts on the split when either half is in front,
    /// as Pin Pair in that split's menu does.
    func pinActive() {
        if let pair = pair(of: activeID) {
            pinPair(pair)
        } else if let active, !active.isBlank {
            pin(active)
        }
    }

    /// The field's Unpin Tab returns a pinned split to Today as a pair.
    func unpinActive() {
        if let pair = pinPair(of: activeID) {
            unpinPair(pair)
        } else if let active {
            unpin(active)
        }
    }

    /// The pair `id` is half of, when both its halves are pins.
    func pinPair(of id: Tab.ID?) -> Pair? {
        guard let pair = pair(of: id),
              pair.members.allSatisfy({ tab(id: $0)?.pin != nil }) else { return nil }
        return pair
    }

    /// Every page has a saved place, either in the pin grid or the sidebar.
    func storedSplit(of id: Tab.ID?) -> Pair? {
        guard let pair = pair(of: id), pair.members.allSatisfy({ id in
            guard let tab = tab(id: id) else { return false }
            return tab.pin != nil || tab.kept
        }) else { return nil }
        return pair
    }

    /// A drag can start on any pane. Never fall back to pinning one page
    /// when the drag represents a split, even if it cannot be pinned now.
    @discardableResult
    func pinDraggedSplit(_ tab: Tab, cell: Int) -> Bool {
        guard let pair = pair(of: tab.id) else { return false }
        guard canPinPair(pair) else { return true }
        pinPair(pair, cell: cell)
        return true
    }

    /// The second half of a pinned pair whose first is `tab`: the square
    /// draws both. Nil for any other tab.
    func pinMate(of tab: Tab) -> Tab? {
        guard let pair = pinPair(of: tab.id), pair.first == tab.id else { return nil }
        return self.tab(id: pair.second)
    }

    /// All pages represented by one pinned split square.
    func pinMembers(of tab: Tab) -> [Tab] {
        guard let pair = pinPair(of: tab.id) else { return [tab] }
        return pair.members.compactMap { self.tab(id: $0) }
    }

    /// The second half of a pinned pair: no cell of its own in the grid.
    func pinTucked(_ tab: Tab) -> Bool {
        guard tab.pin != nil, let pair = pinPair(of: tab.id) else { return false }
        return pair.first != tab.id
    }

    /// The pins as the grid has them, a pinned pair one cell.
    var gridPins: [Tab] {
        guard !pairs.isEmpty else { return tabs.filter { $0.pin != nil } }
        return tabs.filter { $0.pin != nil && !pinTucked($0) }
    }

    /// How many cells the grid has: the pins, a pinned pair one.
    var pinCellCount: Int {
        guard !pairs.isEmpty else { return pinnedCount }
        return pinnedCount - pairs.filter { pinPair(of: $0.first) != nil }.reduce(0) { $0 + $1.members.count - 1 }
    }

    /// The pair on screen when `id` is in front: its pair, unless that is
    /// a pinned pair with a half put down, which leaves `id` alone.
    func shownPair(of id: Tab.ID?) -> Pair? {
        guard let pair = pair(of: id) else { return nil }
        if pair.visible.count < 2 { return nil }
        if pinPair(of: id) != nil, pair.members.contains(where: { tab(id: $0)?.pairRest == true }) { return nil }
        return pair
    }

    /// Whether this pair can be pinned as one: two tabs of yours, neither
    /// a pin nor sealed. A half that is a pin's copy, carried beside the
    /// other as Arc carries a pin (Split.swift's `carried`), counts as that
    /// pin: two pins put side by side pin as one square of the two
    /// (feedback #349). A kept or filed tab's copy is pinned itself.
    func canPinPair(_ pair: Pair) -> Bool {
        let members = pair.members.compactMap { tab(id: $0) }
        guard members.count == pair.members.count, members.count >= 2 else { return false }
        func pinnable(_ tab: Tab) -> Bool {
            guard tab.pin == nil, !tab.bench, !tab.isBlank, tab.address != nil else { return false }
            if carriedHome(tab)?.pin != nil, pinHome(of: tab) == nil { return false }
            return !Agents.shared.sealed(tab) && !folderBook.theirs(tab)
        }
        guard members.allSatisfy(pinnable) else { return false }
        let homes = members.compactMap { pinHome(of: $0)?.id }
        if Set(homes).count != homes.count { return false }
        return true
    }

    /// The pin `tab` is a copy of, still on its page and in no pair: the
    /// one that goes into a pinned pair in the copy's place.
    func pinHome(of tab: Tab) -> Tab? {
        guard tab.pin == nil, let home = carriedHome(tab), home.pin != nil, pair(of: home.id) == nil else { return nil }
        return home
    }

    /// The pair with each pin's copy in it swapped for the pin itself, on
    /// screen in the copy's place, the copy closed: no page pinned twice.
    private func pinsInPlace(of pair: Pair) -> Pair {
        let swaps = pair.members.compactMap { id in tab(id: id).flatMap { copy in pinHome(of: copy).map { (copy, $0) } } }
        guard !swaps.isEmpty, let index = pairs.firstIndex(of: pair) else { return pair }
        settleNow()
        var next = pair
        let replacements = Dictionary(uniqueKeysWithValues: swaps.map { ($0.0.id, $0.1.id) })
        func replace(_ id: Tab.ID) -> Tab.ID { replacements[id] ?? id }
        next.first = replace(next.first)
        next.second = replace(next.second)
        next.more = next.more?.map(replace)
        next.minimized = next.minimized.map(replace)
        next.parked = next.parked?.map(replace)
        next.sizes = next.sizes.map { Dictionary(uniqueKeysWithValues: $0.map { (replace($0.key), $0.value) }) }
        let front = swaps.first { $0.0.id == activeID }
        var row = tabs.filter { tab in !swaps.contains { $0.1 === tab } }
        for (copy, home) in swaps {
            if let at = row.firstIndex(where: { $0 === copy }) { row.insert(home, at: at) }
        }
        // The row and the pair set together, as `replace` sets them.
        splitBook.keeping = true
        splitBook.staging = true
        pairs[index] = next
        lay(row)
        if let front { activeID = front.1.id }
        splitBook.keeping = false
        splitBook.staging = false
        restage(from: front?.0.id)
        for (copy, home) in swaps {
            home.pairRest = false
            if !home.wake() { home.revive() }
            close(copy)
        }
        return next
    }

    /// Pin Pair: both halves pins, still a pair, one square at the grid's
    /// end; the row leaves Today. The pair stays on screen as it was.
    /// `cell`: the grid's cell the square goes to, for a pair row dragged
    /// up into the pins, as Dia pins a split by dragging it there; it
    /// lands from the hand, so it doesn't grow in.
    func pinPair(_ pair: Pair, cell: Int? = nil) {
        if startsArranging { return arranging { pinPair(pair, cell: cell) } }
        guard canPinPair(pair) else { return }
        let pair = pinsInPlace(of: pair)
        let members = pair.members.compactMap { tab(id: $0) }
        guard members.count == pair.members.count, let a = members.first else { return }
        // Shared with every space only when both can be: a pair is one
        // square, in one place.
        let shared = showsShared(spaceID) && members.allSatisfy(Browser.sharable)
        for tab in members {
            tab.pin = tab.monogram
            tab.kept = false
            tab.nest = nil
            tab.pairRest = false
            // A kept tab's copy is a tab of its own now, never closed with
            // the pair (`dropCarried`).
            tab.carriedFrom = nil
            tab.carriedPage = nil
            // A pin shared before, in a pair that can't be: this space's.
            tab.everywhere = shared ? (tab.everywhere ?? tab.id) : nil
        }
        // At the end of the pins, or of the shared ones for a shared pair,
        // the first on the left.
        let ids = Set(members.map(\.id))
        var row = tabs.filter { !ids.contains($0.id) }
        let pins = row.prefix { $0.pin != nil }.count
        let sharedEnd = row.prefix { $0.everywhere != nil }.count
        var at = shared ? sharedEnd : pins
        if let cell {
            at = Self.pinRow(forCell: cell, in: row, pins: pins, grid: gridPins)
            if showsShared(spaceID) { at = shared ? min(at, sharedEnd) : max(at, sharedEnd) }
        }
        row.insert(contentsOf: members, at: at)
        if cell == nil { pinGrowing = a.id }
        lay(row)
        writeSession(now: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            if self?.pinGrowing == a.id { self?.pinGrowing = nil }
        }
    }

    /// Unpin Pair: both halves back among today's, as a pair row at the
    /// head of them, under the kept.
    func unpinPair(_ pair: Pair) {
        if startsArranging { return arranging { unpinPair(pair) } }
        let members = pair.members.compactMap { tab(id: $0) }
        guard members.count == pair.members.count else { return }
        for tab in members {
            tab.pairRest = false
            if editingPin == tab.id { editingPin = nil }
            tab.pin = nil
            tab.everywhere = nil
        }
        let ids = Set(members.map(\.id))
        var row = tabs.filter { !ids.contains($0.id) }
        row.insert(contentsOf: members, at: min(keptEnd, row.count))
        lay(row)
        restage()
        writeSession(now: true)
    }

    /// Separate on a pinned pair: two pins, side by side in the grid, the
    /// one in front keeping the width.
    func separatePinPair(_ pair: Pair) {
        for id in pair.members { tab(id: id)?.pairRest = false }
        if stagePair == pair {
            separate(pair)
        } else {
            pairs.removeAll { $0.first == pair.first && $0.second == pair.second }
            writeSession(now: true)
        }
    }

    /// A click on a pinned pair's square: a half put down comes back, and
    /// both are on screen, the first in front, or the one clicked.
    func openPinPair(_ pair: Pair, front: Tab.ID? = nil) {
        guard let first = tab(id: front ?? pair.first) else { return }
        let rested = pair.members.compactMap { tab(id: $0) }.filter(\.pairRest)
        for tab in rested { tab.pairRest = false }
        if !rested.isEmpty, pair.contains(activeID) {
            // Already in front, alone: the other half comes back beside it.
            restage()
            if let active { wakeVisiblePanes(of: active) }
            rememberSplit()
            if activeID != first.id { select(first) }
            return
        }
        select(first)
    }

    /// One half's cross on a pinned pair on screen: that half is put down,
    /// as a pin is, the other takes the width, and the square keeps both.
    /// False when `tab` is no half of a pinned pair on screen.
    func putDownPinHalf(_ tab: Tab) -> Bool {
        guard tab.pin != nil, let pair = pinPair(of: tab.id), stagePair == pair,
              pair.visible.contains(tab.id), let other = partner(of: tab), !other.pairRest else {
            return false
        }
        if pair.members.count > 2 {
            // A stored split is one pin, just like a kept split. The
            // per-tab close path must not park panes one at a time here:
            // a parked pane is still part of the pin even when only two
            // panes are visible, and must go through the group close too.
            closeStoredSplit(pair)
            return true
        }
        leave(pair, keeping: other.id) { [self] in
            // The other half in front however the leaving ends, cut short
            // too (`settleNow`), never the half put down.
            if activeID == tab.id { activeID = other.id }
            tab.pairRest = true
            tab.rest(closing: true)
            if tab.awayFromHome { tab.sendHome() }
            writeSession(now: true)
        }
        return true
    }

    /// A stored split uses the same batch close as a kept split.
    func closeStoredSplit(_ pair: Pair) {
        let members = pair.members.compactMap { tab(id: $0) }
        guard members.count == pair.members.count else { return }
        shut(members, byKey: true)
    }

    /// The pairs pinned as one among `pins`, from the row on screen and
    /// the shared pins put aside, for their file.
    func pinPairs(among pins: [Tab]) -> [Pair] {
        let ids = Set(pins.filter { $0.pin != nil }.map(\.id))
        var seen = Set<Tab.ID>()
        return (pairs + (parked[Space.pinsID]?.pairs ?? [])).filter { pair in
            guard pair.members.allSatisfy({ ids.contains($0) && !seen.contains($0) }) else { return false }
            seen.formUnion(pair.members)
            return true
        }
    }

    /// Where in `row` a square put in at the grid's cell `cell` stands:
    /// before the pin in that cell now, a pinned pair's two places one
    /// cell, or after the pins past the last.
    static func pinRow(forCell cell: Int, in row: [Tab], pins: Int, grid: [Tab]) -> Int {
        guard cell >= 0, cell < grid.count, let at = row.firstIndex(where: { $0.id == grid[cell].id }) else { return pins }
        return min(at, pins)
    }

    /// The row index a pin dragged to cell `cell` of the grid goes to, a
    /// pinned pair taking two places in the row and one cell.
    func pinRow(forCell cell: Int, moving tab: Tab, from: Int) -> Int {
        let grid = gridPins
        guard grid.indices.contains(cell), let at = tabs.firstIndex(where: { $0.id == grid[cell].id }) else { return cell }
        // Going later, past a pair: after both of it.
        if cell > from, pinMate(of: grid[cell]) != nil { return at + pinMembers(of: grid[cell]).count - 1 }
        return at
    }

    /// Move the square and all of its pages together in the pins row.
    func movePinGroup(_ tab: Tab, toCell cell: Int) {
        let members = pinMembers(of: tab)
        let ids = Set(members.map(\.id))
        let grid = gridPins
        guard let from = grid.firstIndex(where: { $0.id == tab.id }), from != cell else { return }
        let target = Self.pinRow(forCell: cell, in: tabs.filter { !ids.contains($0.id) },
                                 pins: pinnedCount - members.count, grid: grid)
        var row = tabs.filter { !ids.contains($0.id) }
        let after = cell > from && grid.indices.contains(cell) ? pinMembers(of: grid[cell]).count : 0
        let at = min(max(0, target + after), row.prefix { $0.pin != nil }.count)
        row.insert(contentsOf: members, at: at)
        lay(row)
        writeSession(now: true)
    }

    /// Translate a tab row position into a grid cell, counting each split once.
    func pinCell(forRow index: Int) -> Int {
        let before = Set(tabs.prefix(max(0, index)).map(\.id))
        return gridPins.filter { before.contains($0.id) }.count
    }
}
