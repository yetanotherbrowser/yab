import SwiftUI
import AppKit
import WebKit

/// What the cross on a split pane does. Explicit tab and split commands keep
/// their own behavior.
enum SplitCrossAction: String, CaseIterable, Sendable {
    case remove, close

    static let key = "split.cross-action"
    var title: String {
        switch self {
        case .remove: return "Remove from Split View"
        case .close: return "Close Tab"
        }
    }

    nonisolated static func read(in store: UserDefaults) -> Self {
        store.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .remove
    }
}

// Two tabs side by side in the window.
//
// Both stay tabs like any other: in the row, in the session, in ⌃Tab's
// grid and among the open pages ⌘T finds. The pair is only which two, in
// the row's order, and how much of the width the first one has. The tab
// in front, `activeID`, is whichever half was last clicked, so everything
// that acts on the page in front, ⌘L, ⌘R, ⌘F, the zoom, acts on that half
// without knowing there are two.
//
// Each half is drawn with the address bar on top of it, whatever the
// setting: its own back, forward and reload on the left, the site in the
// middle. Downloads, the update and the extensions stand only in the right
// half's, so there is one of each.
//
// A web view made another width lays its whole page out again in WebKit,
// and the main thread can wait up to half a second on it. So nothing here
// resizes a page while anything moves: entering, separating, the divider
// under the hand. The page is held at the size it had and cut to its new
// outline (see StageView.hold), and given its new size once, when the
// motion is over.

/// Which two tabs, and the first one's share of the width.
struct Pair: Equatable, Codable {
    /// In the row's order: the first is the left half.
    var first: Tab.ID
    var second: Tab.ID
    /// The left half's share of the room the two have, the divider aside.
    var share: CGFloat = 0.5
    /// A pane put in the top strip. The pair and its width stay intact.
    var minimized: Tab.ID? = nil

    /// Additional panes in row order. Nil in older sessions and two-pane splits.
    var more: [Tab.ID]? = nil
    var parked: [Tab.ID]? = nil
    /// An optional name for the group, independent of its tabs' names.
    var name: String? = nil
    /// An optional icon for the group, independent of its tabs' site icons.
    var customMark: String? = nil
    /// Relative widths by pane, retained when a pane is parked or reordered.
    var sizes: [Tab.ID: CGFloat]? = nil

    var members: [Tab.ID] { [first, second] + (more ?? []) }
    var resting: [Tab.ID] { (minimized.map { [$0] } ?? []) + (parked ?? []) }
    var visible: [Tab.ID] { members.filter { !resting.contains($0) } }
    var visibleSizes: [CGFloat] { relativeSizes(for: visible) }

    func relativeSizes(for panes: [Tab.ID]) -> [CGFloat] {
        let weights = panes.map { id -> CGFloat in
            let value = sizes?[id] ?? 1
            return value.isFinite && value > 0 ? value : 1
        }
        let total = weights.reduce(0, +)
        return total > 0 ? weights.map { $0 / total } : weights
    }
    /// Save divider proportions without changing the weight of parked panes
    /// relative to the visible group.
    mutating func setVisibleSizes(_ fractions: [CGFloat]) {
        let panes = visible
        guard fractions.count == panes.count, !panes.isEmpty,
              fractions.allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        var weights = sizes ?? [:]
        let total = panes.reduce(CGFloat(0)) { sum, id in
            let weight = weights[id] ?? 1
            return sum + (weight.isFinite && weight > 0 ? weight : 1)
        }
        let fractionTotal = fractions.reduce(0, +)
        for (id, fraction) in zip(panes, fractions) { weights[id] = total * fraction / fractionTotal }
        sizes = weights
        syncTwoShare()
    }
    func contains(_ id: Tab.ID?) -> Bool { id.map { members.contains($0) } ?? false }
    func other(than id: Tab.ID) -> Tab.ID { members.first { $0 != id && !resting.contains($0) } ?? (id == first ? second : first) }

    mutating func park(_ id: Tab.ID) {
        park(id, at: 0)
    }

    mutating func park(_ id: Tab.ID, at slot: Int) {
        guard contains(id), !resting.contains(id) else { return }
        if minimized == nil {
            minimized = id
        } else if slot <= 0 {
            parked = ([minimized].compactMap { $0 } + (parked ?? [])).filter { $0 != id }
            minimized = id
        } else {
            var items = parked ?? []
            let index = min(max(0, slot - 1), items.count)
            items.insert(id, at: index)
            parked = items
        }
        syncTwoShare()
    }

    mutating func unpark(_ id: Tab.ID) {
        if minimized == id {
            minimized = parked?.first
            parked = parked.map { Array($0.dropFirst()) }
        } else { parked?.removeAll { $0 == id } }
        syncTwoShare()
    }

    private mutating func syncTwoShare() {
        guard sizes != nil, visible.count == 2 else { return }
        share = min(Self.most, max(Self.least, visibleSizes[0]))
    }

    mutating func setTwoShare(_ value: CGFloat) {
        share = value
        let panes = visible
        guard var weights = sizes, panes.count == 2 else { return }
        let total = panes.reduce(CGFloat(0)) { $0 + (weights[$1] ?? 1) }
        weights[panes[0]] = total * value
        weights[panes[1]] = total * (1 - value)
        sizes = weights
    }

    mutating func arrange(_ ids: [Tab.ID]) {
        guard ids.count >= 2 else { return }
        first = ids[0]
        second = ids[1]
        more = ids.count > 2 ? Array(ids.dropFirst(2)) : nil
        syncTwoShare()
    }

    /// Pairs as a session file keeps them, by where each tab stood in it,
    /// made pairs of the tabs just made from it, `made` by that place. A
    /// pair naming a tab that isn't there, the same tab twice, or a tab
    /// another pair already has, is left out: a file written wrong must
    /// never bring back one tab in two pairs.
    static func restore(_ kept: [Session.Pair], made: [Int: Tab.ID]) -> [Pair] {
        var used = Set<Tab.ID>()
        return kept.compactMap { kept in
            let ids = ([kept.first, kept.second] + (kept.more ?? [])).compactMap { made[$0] }
            guard ids.count == 2 + (kept.more?.count ?? 0), Set(ids).count == ids.count,
                  ids.allSatisfy({ !used.contains($0) }), kept.share.isFinite else { return nil }
            used.formUnion(ids)
            let minimized = kept.minimized.flatMap { made[$0] }.flatMap { ids.contains($0) ? $0 : nil }
            let parked = (kept.parked ?? []).compactMap { made[$0] }.filter { ids.contains($0) && $0 != minimized }
            return Pair(first: ids[0], second: ids[1], share: min(most, max(least, CGFloat(kept.share))),
                        minimized: minimized, more: ids.count > 2 ? Array(ids.dropFirst(2)) : nil,
                        parked: parked.isEmpty ? nil : parked, name: kept.name, customMark: kept.customMark,
                        sizes: kept.sizes.map { Dictionary(uniqueKeysWithValues: $0.compactMap { index, size in
                            guard let id = made[index], ids.contains(id), size.isFinite, size > 0 else { return nil }
                            return (id, CGFloat(size))
                        }) })
        }
    }

    /// Neither half narrower than a quarter.
    static let least: CGFloat = 0.25
    static let most: CGFloat = 0.75
    /// The divider: the room between the two cards, and what takes the hand.
    static let gap: CGFloat = 8
    /// The line round the half in front: the ink, faint, as Arc draws
    /// its; the accent there was one more color beside two sites'.
    static let ring = Palette.NS.ink.withAlphaComponent(0.3)
    /// Nor narrower than this: back, forward and reload, the way out, and
    /// between them a site's name that still reads. Where the page hasn't
    /// the room for two of these, there is no split to be had: not asked
    /// for from ⌘T or a tab's menu, nowhere to let a tab go, and a window
    /// with a pair on screen goes no narrower.
    static let narrowest: CGFloat = 320
    /// The page two halves and the divider need.
    static let room = 2 * narrowest + gap

    /// The left half's width in a room this wide, at this share, kept to
    /// the quarter and the points both. A room short of two halves, a pair
    /// brought back or the column let out in a narrow window, halves.
    static func left(in width: CGFloat, share: CGFloat) -> CGFloat {
        let both = width - gap
        guard both > 0 else { return 0 }
        let least = min(0.5, max(Pair.least, narrowest / both))
        return (both * min(1 - least, max(least, share))).rounded()
    }

    /// The share the divider stands at when asked for this one, in a room
    /// this wide.
    static func held(_ share: CGFloat, in width: CGFloat) -> CGFloat {
        let both = width - gap
        guard both > 0 else { return min(most, max(least, share)) }
        return left(in: width, share: share) / both
    }
}

/// Where a tab stands in a pair, for the row and the column to join it to
/// its other half.
enum Joint: Equatable {
    case first, second
}

/// Which part of the room a stage takes.
enum Side: Equatable {
    case whole, left, right, gap
}

/// The share while the divider is in the hand, watched only by the room the
/// halves stand in: it changes on every move of the mouse, and watched by the
/// window the whole window was worked out again each time.
@MainActor
final class SplitDrag: ObservableObject {
    @Published var share: CGFloat?
    @Published var many: [CGFloat]?
    /// The halves are held and the hand's moves may reach them.
    var armed = false
    /// The share when the divider was taken.
    var grabbed: CGFloat?
    /// The last share asked for before the halves were held.
    var waiting: CGFloat?
    /// The divider is moved by SplitRule's layers, not by SwiftUI: its own
    /// grip gives way to theirs.
    @Published var ruled = false
}

/// What the pointer is on that a half answers to, watched only by the
/// small views that show it (HalfHint, LeaveMark): a chip, whose half is
/// outlined faintly, and a half's cross, whose half dims and whose chip is
/// outlined, it being the one to go back to the list.
@MainActor
final class SplitHint: ObservableObject {
    @Published var hinted: Tab.ID?
    @Published var leaving: Tab.ID?

    func hint(_ id: Tab.ID, _ on: Bool) {
        let next = on ? id : (hinted == id ? nil : hinted)
        if next != hinted { hinted = next }
    }

    func leave(_ id: Tab.ID, _ on: Bool) {
        let next = on ? id : (leaving == id ? nil : leaving)
        if next != leaving { leaving = next }
    }
}

/// Room made beside the lone page in front for a tab carried over it
/// (Browser.previewSplit), watched only by what it moves: the halves' room,
/// which places the page in the half it keeps, that page's band and paper,
/// and its stage, held while it moves.
@MainActor
final class SplitPreview: ObservableObject {
    /// The side the carried tab would take.
    @Published var room: Side?
    /// Being made or given back: the page held, WebKit following.
    @Published var moving = false
    /// A tab is in the hand over a lone page: the band a half has is built
    /// under it already, out of sight and no height, so making room only
    /// lays it out. Built when room was made, it was a third of that
    /// frame (SplitDeck.begin).
    @Published var warm = false
    /// A drag-only pane order. The carried pane's stage keeps its place but
    /// fades out, leaving the live card in the slot while the other panes move.
    @Published var panes: [Tab.ID]?
    @Published var sizes: [CGFloat]?
    @Published var parking: [Tab.ID]?
    @Published var draggedPane: Tab.ID?

    /// Only a temporary pane order can replace the saved two-pane divider.
    func layoutShare(_ saved: CGFloat, dragging: CGFloat?) -> CGFloat {
        if let dragging { return dragging }
        guard panes?.count == 2, let sizes, sizes.count == 2 else { return saved }
        return min(Pair.most, max(Pair.least, sizes[0]))
    }

    func clearDrag() {
        panes = nil
        sizes = nil
        parking = nil
        draggedPane = nil
    }

    /// The side a lone page in front is laid in, `laid` otherwise.
    func side(_ laid: Side, alone: Bool) -> Side {
        guard alone, laid == .whole, let room else { return laid }
        return room == .left ? .right : .left
    }
}

/// What the split keeps that nothing draws from.
@MainActor
final class SplitBook {
    /// The thumbnail flight lives outside the page's layout and stops when
    /// another minimize or restore starts.
    let paneFlight = SplitPaneFlight()
    /// Each half's frame in the window, from its top left, for a click to
    /// say which half it fell in.
    var frames: [Tab.ID: CGRect] = [:]
    var clicks: Any?
    var clipTurn = 0
    /// A change of shape under way; the stages keep the pair they had
    /// until it is over.
    var frozen = false
    var turns = 0
    /// What a change of shape under way is still to do, the pair taken
    /// apart or the tab closed, for `settleNow` to do at once.
    var pending: (() -> Void)?
    /// The half that stays when it is done, for the tab in front.
    var keep: Tab.ID?
    /// The half removed before the remaining stage starts expanding.
    var departing: Tab.ID?
    /// Keeping the pairs right is under way: what it assigns itself is not
    /// to start it again.
    var keeping = false
    /// Several changes to the pairs, the row and the tab in front made as
    /// one: the stages are worked out once, after the last. Worked out after
    /// each, a pair between two states took the tab it was keeping off the
    /// screen for a moment, and with it the question it had up and the
    /// frame its half was last measured at.
    var staging = false
    /// When the curves of the room being made were first handed to Core
    /// Animation (`previewSplit`).
    var roomBegun: CFTimeInterval?
    /// How wide the halves' room is, for the divider's share. Kept here,
    /// not as state of the window's, which would draw the whole window
    /// again whenever it changes.
    var room: CGFloat = 0
    /// Where the halves' room is in the window, from its top left: the
    /// page, or the two halves and the divider.
    var place: CGRect = .zero
    /// A half's band, how tall and its top corners, for SplitRule.
    var bar: CGFloat = 0
    var corner: CGFloat = 0
    /// When the last pair was asked for and when it started to move, for
    /// the bench.
    var asked: CFTimeInterval = 0
    var moved: CFTimeInterval = 0
}

extension Browser {
    /// Apply an agent's explicit layout change synchronously so its receipt
    /// describes the committed layout, even when a pane flight is in progress.
    func setPaneParked(_ id: Tab.ID, parked: Bool) -> Bool {
        settleNow()
        guard let index = pairs.firstIndex(where: { $0.contains(id) }), let pane = tab(id: id) else { return false }
        let group = pairs[index]
        if parked {
            guard group.visible.contains(id), group.visible.count > 1 else { return false }
            if activeID == id, let other = group.visible.first(where: { $0 != id }).flatMap({ tab(id: $0) }) { focus(other) }
            pairs[index].park(id)
        } else {
            guard group.resting.contains(id) else { return false }
            pairs[index].unpark(id)
            pane.pairRest = false
            if !pane.wake() { pane.revive() }
            if stagePair?.contains(id) == true { focus(pane) } else { select(pane) }
        }
        restage()
        rememberSplit()
        return true
    }

    /// Native split.close keeps every tab, including a temporary copy of
    /// a pin. Finish the separation before taking the operation's snapshot.
    func separateSplit(containing id: Tab.ID) -> Bool {
        guard let group = pair(of: id), splitBook.pending == nil,
              !group.contains(pendingPane), !group.contains(flyingPane) else { return false }
        let panes = group.members.compactMap { tab(id: $0) }
        guard panes.count == group.members.count else { return false }
        settleNow()
        guard let index = pairs.firstIndex(where: { $0.members == group.members }) else { return false }
        for pane in panes {
            pane.carriedFrom = nil
            pane.carriedPage = nil
            pane.pairRest = false
            splitShots[pane.id] = nil
        }
        // A native action must finish the entire group before reporting success.
        // The animated leave path can finish later or select a carried pin.
        pairs.remove(at: index)
        restage()
        rememberSplit()
        return group.members.allSatisfy { pair(of: $0) == nil }
    }

    func renameSplit(containing id: Tab.ID, to name: String?) -> Bool {
        guard let index = pairs.firstIndex(where: { $0.contains(id) }) else { return false }
        let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        pairs[index].name = clean?.isEmpty == false ? clean : nil
        rememberSplit()
        return true
    }

    func setSplitMark(containing id: Tab.ID, to mark: String?) {
        guard let index = pairs.firstIndex(where: { $0.contains(id) }) else { return }
        pairs[index].customMark = mark
        rememberSplit()
    }

    /// The pane parked above the current page, if its pair is in front.
    var minimizedPane: Tab.ID? {
        minimizedPanes.first
    }

    var minimizedPanes: [Tab.ID] {
        var ids = pair(of: activeID)?.resting ?? []
        if let pendingPane, pair(of: activeID)?.contains(pendingPane) == true, !ids.contains(pendingPane) {
            let pendingSlot = splitPreview.parking?.firstIndex(of: pendingPane) ?? ids.count
            ids.insert(pendingPane, at: min(max(0, pendingSlot), ids.count))
        }
        return ids
    }

    private func preparePaneFlight() {
        let window = BrowserWindows.shared.window(for: self) ?? Links.window
        splitBook.paneFlight.prepare(window: window, band: ContentView.bandHeight(sidebar: prefs.sidebar, stripAway: stripAway))
    }

    @discardableResult
    func minimizePane(_ id: Tab.ID, at slot: Int = 0, from draggedFrame: CGRect? = nil) -> Bool {
        guard splitShown, pendingPane == nil, flyingPane == nil,
              let pair = stagePair, pair.visible.contains(id), pair.visible.count > 1,
              let other = tab(id: pair.other(than: id)), let pane = tab(id: id) else { return false }
        settleNow()
        let origin: CGRect
        if let measured = splitBook.frames[id], measured.width > 0, measured.height > 0,
           splitBook.place.intersects(measured) {
            origin = measured
        } else if pair.visible.count > 2, let slot = pair.visible.firstIndex(of: id) {
            origin = ManySplitLayout.frames(in: splitBook.place, count: pair.visible.count, sizes: pair.visibleSizes)[slot]
        } else {
            origin = SplitLayout(share: pair.share).frame(for: pair.visible.first == id ? .left : .right, in: splitBook.place)
        }
        preparePaneFlight()
        let image: NSImage
        if pane.note != nil {
            // Notes have a translucent SwiftUI surface around their web
            // editor. Recreate that surface so a cached page snapshot
            // cannot replace its transparency in the parked card.
            image = SplitPaneFlight.placeholder(pane, size: origin.size)
        } else if let current = splitShots[id] {
            image = current
        } else {
            image = pane.splitPreview ?? (pane.builtPage as? ChromiumPage)?.lastPicture ?? pane.cover
                ?? SplitPaneFlight.placeholder(pane, size: origin.size)
        }
        splitShots[id] = image
        // Resolve the destination from the model, before the shelf mounts.
        // A slow or failed page snapshot must never cancel the flight.
        let picture = SplitPaneFlight.picture(image, of: pane, in: self, size: origin.size)
        var restingOrder = pair.resting.filter { $0 != id }
        restingOrder.insert(id, at: min(max(0, slot), restingOrder.count))
        let flightOrigin = draggedFrame.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? origin
        let animated = splitBook.paneFlight.minimize(id, from: flightOrigin, order: restingOrder, image: picture) { [weak self] in
            self?.endPaneFlight(id)
        }
        withAnimation(Motion.reshape) {
            // Put the in-flight card in its final slot from its first frame.
            // Appending it temporarily to the shelf makes every existing
            // parked card slide when the pair commits the new order.
            splitPreview.parking = restingOrder
            pendingPane = id
            flyingPane = animated ? id : nil
        }
        let finish = { [weak self, weak other] in
            guard let self, self.pendingPane == id else { return }
            withAnimation(Motion.reshape) {
                if self.activeID == id, let other { self.focus(other) }
                if let index = self.pairs.firstIndex(where: { $0.contains(id) }) {
                    self.pairs[index].park(id, at: slot)
                }
                self.pendingPane = nil
                self.splitPreview.clearDrag()
            }
            self.rememberSplit()
        }
        if animated {
            DispatchQueue.main.asyncAfter(deadline: .now() + SplitPaneFlight.duration * 0.28, execute: finish)
        } else {
            finish()
        }
        return true
    }

    func restorePane(_ id: Tab.ID, at slot: Int? = nil) {
        guard pendingPane == nil, flyingPane == nil,
              let index = pairs.firstIndex(where: { $0.resting.contains(id) }),
              let pane = tab(id: id) else { return }
        settleNow()
        let pair = pairs[index]
        let room = splitBook.place
        var restored = pair
        restored.unpark(id)
        if let slot {
            var members = restored.members.filter { $0 != id }
            let visible = restored.visible.filter { $0 != id }
            let destination = min(max(0, slot), visible.count)
            let at = destination < visible.count
                ? (members.firstIndex(of: visible[destination]) ?? members.count)
                : (visible.last.flatMap { members.firstIndex(of: $0) }.map { $0 + 1 } ?? members.count)
            members.insert(id, at: at)
            restored.arrange(members)
        }
        let destination: CGRect
        if restored.visible.count > 2, let slot = restored.visible.firstIndex(of: id) {
            destination = ManySplitLayout.frames(in: room, count: restored.visible.count, sizes: restored.visibleSizes)[slot]
        } else {
            destination = SplitLayout(share: restored.share).frame(for: restored.visible.first == id ? .left : .right, in: room)
        }
        // Clicking a shelf card restores from the shelf with the genie flight.
        // A drag already has its own carried preview, so dropping it into the
        // split should place the pane directly instead of starting a second
        // flight from the parked card.
        let animated: Bool
        if slot == nil {
            preparePaneFlight()
            let image = splitShots[id] ?? SplitPaneFlight.placeholder(pane, size: destination.size)
            animated = splitBook.paneFlight.restore(
                id, to: destination, order: pair.resting,
                image: SplitPaneFlight.picture(image, of: pane, in: self, size: destination.size)
            ) { [weak self] in self?.endPaneFlight(id) }
        } else {
            animated = false
        }
        flyingPane = animated ? id : nil
        withAnimation(Motion.reshape) {
            // A pinned half can also have been put down through the pin
            // controls. A restored visible pane must participate in the
            // stage, or shownPair returns nil and its band disappears.
            for member in restored.visible {
                if let tab = tab(id: member), tab.pairRest { tab.pairRest = false }
            }
            if slot != nil {
                // Keep the row and the split in the same order while neither
                // observer is allowed to normalize the other halfway through.
                let positions = tabs.indices.filter { pair.contains(tabs[$0].id) }
                let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
                var row = tabs
                for (position, member) in zip(positions, restored.members) {
                    if let tab = byID[member] { row[position] = tab }
                }
                splitBook.keeping = true
                splitBook.staging = true
                pairs[index] = restored
                lay(row)
                splitBook.keeping = false
                splitBook.staging = false
                restage()
            } else {
                pairs[index].unpark(id)
            }
            // Focusing an already staged pane does not go through select's
            // normal wake path. A pane restored from the session may still
            // have only its saved address, with no page built yet.
            if !pane.wake() { pane.revive() }
            if stagePair?.contains(id) == true { focus(pane) } else { select(pane) }
            restage()
        }
        splitShots[id] = nil
        rememberSplit()
    }

    private func endPaneFlight(_ id: Tab.ID) {
        guard flyingPane == id else { return }
        flyingPane = nil
    }

    // MARK: - asking

    func pair(of id: Tab.ID?) -> Pair? {
        guard let id, !pairs.isEmpty else { return nil }
        return pairs.first { $0.contains(id) }
    }

    func partner(of tab: Tab) -> Tab? {
        guard let pair = pair(of: tab.id) else { return nil }
        let other = pair.other(than: tab.id)
        return tabs.first { $0.id == other }
    }

    func joint(of id: Tab.ID) -> Joint? {
        guard let pair = pair(of: id) else { return nil }
        return pair.first == id ? .first : .second
    }

    /// Both halves are on screen, the pair proper: not while one of them is
    /// growing over the other on the way in or out.
    var splitShown: Bool { stagePair != nil && wide == nil }

    /// A tab that is one of the two halves on screen.
    func onScreen(_ id: Tab.ID) -> Bool {
        id == activeID || stagePair?.contains(id) == true || peeking.map { $0.id == id && isLive($0) } == true
    }

    /// Whether these two can be put side by side: two tabs of yours, loose
    /// or in a folder of yours, neither a pin nor in a pair already, nor in
    /// an agent's folder.
    func canPair(_ a: Tab, _ b: Tab) -> Bool {
        guard a.id != b.id, splitFits else { return false }
        return [a, b].allSatisfy { tab in
            tab.pin == nil && !tab.bench && pair(of: tab.id) == nil
                && !folderBook.theirs(tab) && tabs.contains { $0.id == tab.id }
        }
    }

    /// The row with `other` beside `current`, the pair in one place:
    /// `current`'s. `other` is loose here, or a copy of a pin or a kept tab
    /// (`carried`), which stays where it is.
    private func pairRow(_ other: Tab, with current: Tab, leading: Bool) -> [Tab] {
        let (anchor, moving) = (current, other)
        if moving.nest !== anchor.nest || moving.kept != anchor.kept {
            moving.nest = anchor.nest
            moving.kept = anchor.kept
        }
        var row = tabs.filter { $0.id != moving.id }
        // A copy of the page in front: at the top of today's, just past
        // the pins and the kept, in the column and the strip alike.
        if !row.contains(where: { $0.id == anchor.id }) { row.insert(anchor, at: min(keptEnd, row.count)) }
        let here = row.firstIndex { $0.id == anchor.id } ?? row.count - 1
        // In the pair's order: the first on the left.
        let movingFirst = (moving.id == other.id) == leading
        row.insert(moving, at: movingFirst ? here : here + 1)
        return row
    }

    /// The page has the room for two halves.
    var splitFits: Bool {
        splitBook.place.width >= Pair.room || (splitBook.place.width > 0 && pair(of: activeID) != nil)
    }

    /// Whether this tab can take a half of a pair: a tab of yours, loose or
    /// in a folder of yours, neither a pin nor in a pair already, nor in an
    /// agent's folder.
    func canPlace(_ tab: Tab) -> Bool {
        tab.pin == nil && !tab.bench && pair(of: tab.id) == nil
            && !folderBook.theirs(tab) && tabs.contains { $0.id == tab.id }
    }

    /// Whether `tab` can be carried beside `current` to make a pair (SplitDeck):
    /// as `canPair`, but a pin, a kept tab or one in a folder of yours may be
    /// carried too, its page brought as a copy among today's while it stays
    /// where it is, as Arc does with its pinned tabs (`carried`).
    func canCarry(_ tab: Tab, beside current: Tab) -> Bool {
        guard tab.id != current.id, splitFits, !tab.bench, !folderBook.theirs(tab), pair(of: tab.id) == nil,
              tabs.contains(where: { $0.id == tab.id }), tab.address != nil else { return false }
        guard !current.bench, !folderBook.theirs(current), tabs.contains(where: { $0.id == current.id }) else { return false }
        if pinPair(of: current.id) != nil {
            // A newly added page becomes a pin in the pinned split itself.
            // Existing pins still cannot be carried into another pinned split.
            return tab.pin == nil && !Agents.shared.sealed(tab)
        }
        return true
    }

    /// A tab that keeps its place when carried into a pair: a copy goes.
    static func stays(_ tab: Tab) -> Bool { tab.pin != nil || tab.kept || tab.nest != nil }

    /// The tab that goes into the pair for `tab`: itself, or, for one that
    /// stays where it is, a new tab of today's on the same page.
    private func carried(_ tab: Tab) -> Tab {
        guard Self.stays(tab), let address = tab.address else { return tab }
        let url = Browser.page(address)
        let copy = Tab(configuration: configuration(for: url))
        prepare(copy)
        if let note = tab.note {
            installNote(TabNote(text: note.saved), on: copy)
        } else {
            copy.go(to: url)
        }
        // It goes with the pair (`carriedHome`), and closed on its own it
        // goes back to the tab it is a copy of.
        copy.carriedFrom = tab.id
        copy.carriedPage = url
        copy.from = tab.id
        return copy
    }

    /// The pin, kept tab or filed one `tab` is a copy of (`carried`), while
    /// the copy is still on that page, with nowhere to go back to: a copy
    /// taken to another page since is a tab like any other. Nil for any
    /// other tab, or when the one it was copied from is gone.
    func carriedHome(_ tab: Tab) -> Tab? {
        guard let id = tab.carriedFrom, !tab.hasBackHistory else { return nil }
        // Gone to another site, by a page not counted in its history (a
        // tab asleep, an address typed over it): kept.
        let site = { (url: URL?) -> Substring? in
            guard let host = url?.host()?.lowercased() else { return nil }
            return host.hasPrefix("www.") ? host.dropFirst(4) : Substring(host)
        }
        if let was = tab.carriedPage, let now = tab.address, site(now) != site(was) { return nil }
        return tabs.first { $0.id == id && $0.id != tab.id }
    }

    /// Halves no longer in a pair that were copies of a pin, a kept tab or
    /// a filed one, still on its page: closed, as in Arc a pin's copy goes
    /// with its split; the pin stays where it is. Once nothing is moving,
    /// so a pair coming apart runs its course first.
    func dropCarried(_ ids: [Tab.ID], tries: Int = 0) {
        guard !ids.isEmpty else { return }
        if (splitBook.frozen || splitting || wide != nil || splitBook.pending != nil), tries < 40 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.dropCarried(ids, tries: tries + 1) }
            return
        }
        for id in ids {
            guard pair(of: id) == nil, let copy = tabs.first(where: { $0.id == id }), carriedHome(copy) != nil else { continue }
            close(copy)
        }
    }

    /// The page ⌘T's "Split View" puts beside a new tab: the one left for it.
    var splitNeighbor: Tab? {
        guard let active else { return nil }
        return tabs
            .filter { $0.id != active.id && !$0.isBlank && canPair($0, active) }
            .max { $0.touched < $1.touched }
    }

    // MARK: - keeping it right

    /// The row changed: a pair whose tab is gone is gone, and the two of a
    /// pair stand side by side in the row, the first before the second,
    /// whatever put something between them.
    func keepPairs() {
        guard !splitBook.keeping, !pairs.isEmpty else { return }
        splitBook.keeping = true
        defer { splitBook.keeping = false }
        // Worked out whole, then the row and the pairs each set once: set as
        // it went, each assignment came back here through the other's didSet.
        let ids = Set(tabs.map(\.id))
        var kept = pairs.compactMap { group -> Pair? in
            let surviving = group.members.filter { ids.contains($0) }
            guard surviving.count >= 2 else { return nil }
            var next = group
            next.arrange(surviving)
            if let id = next.minimized, !ids.contains(id) { next.unpark(id) }
            next.parked = next.parked?.filter { ids.contains($0) }
            return next
        }
        var row = tabs
        var moved = false
        for index in kept.indices {
            var pair = kept[index]
            let members = Set(pair.members)
            let ordered = row.filter { members.contains($0.id) }.map(\.id)
            // A missing extra leaves the split without disturbing its other panes.
            let valid = ordered.filter { ids.contains($0) }
            guard valid.count >= 2 else { continue }
            if valid != pair.members {
                if valid.count == 2 && valid[0] == pair.second && valid[1] == pair.first {
                    pair.share = 1 - pair.share
                }
                pair.arrange(valid)
                if let id = pair.minimized, !valid.contains(id) { pair.unpark(id) }
                pair.parked = pair.parked?.filter { valid.contains($0) }
                kept[index] = pair
            }
            guard let at = row.firstIndex(where: { $0.id == valid[0] }) else { continue }
            let group = row.filter { members.contains($0.id) }
            let indices = row.indices.filter { members.contains(row[$0].id) }
            if indices != Array(at..<(at + group.count)) {
                row.removeAll { members.contains($0.id) }
                row.insert(contentsOf: group, at: min(at, row.count))
                moved = true
            }
        }
        if moved { lay(row) }
        if kept != pairs { pairs = kept }
    }

    /// The row with `id` moved to `index` as a lone tab would be, and its
    /// other half, if it has one, carried with it: the two land where the
    /// one would have, among the tabs that are not theirs.
    static func moving(_ order: [Tab], _ id: Tab.ID, to index: Int, with other: Tab.ID?) -> [Tab] {
        guard let here = order.firstIndex(where: { $0.id == id }) else { return order }
        var alone = order
        let held = alone.remove(at: here)
        alone.insert(held, at: min(max(0, index), alone.count))
        guard let other else { return alone }
        let group = order.filter { $0.id == id || $0.id == other }
        let before = alone.prefix { $0.id != id }.filter { $0.id != other }.count
        var rest = order.filter { $0.id != id && $0.id != other }
        rest.insert(contentsOf: group, at: min(before, rest.count))
        return rest
    }

    /// Which stage shows which tab. A tab keeps its stage for as long as it
    /// is on screen, so a half is never handed from one view to another; a
    /// tab picked in place of the one in front takes that one's stage, so
    /// the page turns there as it always has.
    func restage(from old: Tab.ID? = nil) {
        guard !splitBook.staging else { return }
        // A page gone full screen stays one of its pair: WebKit takes it
        // to a window of its own, and the pair is there when it comes back.
        if !splitBook.frozen {
            // A pinned pair with a half put down shows the other alone.
            let pair = shownPair(of: activeID)
            if stagePair != pair { stagePair = pair }
        }
        // The tab in front first, so it is the one that takes the stage the
        // tab left had, and the page turns there, not on the other half.
        let shown: [Tab.ID] = stagePair.map { pair in
            // Leaving, one of them may be closed already.
            pair.visible
                .filter { id in id != splitBook.departing && tabs.contains { $0.id == id } }
                .sorted { a, b in a == activeID && b != activeID }
        } ?? activeID.map { [$0] } ?? []
        var next = stages
        if next.count < max(2, shown.count) { next += Array(repeating: nil, count: max(2, shown.count) - next.count) }
        let preferred = (old ?? activeID).flatMap { id in stages.firstIndex(of: id) }
        for slot in next.indices where !(next[slot].map(shown.contains) ?? false) { next[slot] = nil }
        for id in shown where !next.contains(id) {
            if let preferred, next[preferred] == nil, id == activeID || stagePair == nil {
                next[preferred] = id
            } else if let free = next.firstIndex(where: { $0 == nil }) {
                next[free] = id
            }
        }
        if next.count > max(2, shown.count) {
            next = next.compactMap { $0 }.map(Optional.some)
            next += Array(repeating: nil, count: max(2, shown.count) - next.count)
        }
        if next != stages {
            let gone = stages.compactMap { $0 }.filter { !next.contains($0) }
            // A tab taking a stage over from another takes its frame too:
            // measured where it is drawn, and drawn in the same place, it is
            // not measured again until something moves.
            for slot in next.indices {
                // Adding a pane can grow `next` beyond the old stage slots.
                // Only existing slots have a frame to hand over.
                if stages.indices.contains(slot), let now = next[slot], let was = stages[slot], now != was, splitBook.frames[now] == nil,
                   let frame = splitBook.frames[was] { splitBook.frames[now] = frame }
            }
            stages = next
            splitBook.frames = splitBook.frames.filter { next.contains($0.key) }
            // A half off the screen, a pair come apart or one of it put in
            // another's place, takes its question down to its tab, as a
            // tab left does (asksFollow): up over nothing, it would wait
            // unseen with nothing on the tab to say so.
            for id in gone where !onScreen(id) {
                guard let tab = tabs.first(where: { $0.id == id }) else { continue }
                // Seen until now, the half beside the tab in front as much
                // as the one in front: its time unwatched starts here. Only
                // the tab left was touched (activeID), so the other half's
                // was still counted from when the pair came up, and a page
                // read beside another for hours slept at the next look.
                tab.touch()
                if !tab.asks.isEmpty, !tab.asks[0].parked { tab.asks[0].parked = true }
            }
        }
        watchHalves()
        floorWindow()
    }

    /// Where each half is in the window, as SplitLayout places them, from
    /// the room and the share: nil with one page.
    func halves() -> (left: CGRect, right: CGRect)? {
        guard splitShown, let pair = stagePair else { return nil }
        let layout = SplitLayout(share: pair.share)
        return (layout.frame(for: .left, in: splitBook.place),
                layout.frame(for: .right, in: splitBook.place))
    }

    /// Which part of the room a stage's tab takes.
    func side(of id: Tab.ID) -> Side {
        guard let pair = stagePair, wide != id else { return .whole }
        return pair.visible.first == id ? .left : .right
    }

    // MARK: - putting two together

    /// Add a tab to the current split, keeping the group contiguous in the row.
    /// Unlike replacing a pane, adding never evicts an existing one.
    private func appendPane(_ given: Tab, to group: Pair, beside page: Tab, leading: Bool, parked: Bool = false, parkingSlot: Int = 0) {
        if pinPair(of: page.id) != nil {
            appendPinnedPane(given, to: group, beside: page, leading: leading,
                             parked: parked, parkingSlot: parkingSlot)
            return
        }
        guard let index = pairs.firstIndex(of: group) else { return }
        let tab = carried(given)
        settleNow()
        cancelTabEdit()
        editing = false
        typed = ""
        var row = tabs.filter { $0.id != tab.id }
        tab.nest = page.nest
        tab.kept = page.kept
        var next = group
        var order = group.members
        guard let pane = order.firstIndex(of: page.id) else { return }
        order.insert(tab.id, at: pane + (leading ? 0 : 1))
        next.arrange(order)
        if parked { next.park(tab.id, at: parkingSlot) }
        guard let at = row.firstIndex(where: { $0.id == page.id }) else { return }
        row.insert(tab, at: at + (leading ? 0 : 1))
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            splitBook.keeping = true
            splitBook.staging = true
            pairs[index] = next
            lay(row)
            if !parked { activeID = tab.id }
            splitBook.keeping = false
            splitBook.staging = false
            restage()
        }
        if !parked, !tab.wake() { tab.revive() }
        tab.touch()
        rememberSplit()
    }

    /// Adding to a pinned split grows the pin group itself. The new page
    /// becomes a pinned member, so it stays in this split after the current
    /// window closes and returns with the group from its saved session.
    private func appendPinnedPane(_ given: Tab, to group: Pair, beside page: Tab, leading: Bool,
                                  parked: Bool = false, parkingSlot: Int = 0) {
        guard pinPair(of: page.id) == group, !group.contains(given.id),
              canCarry(given, beside: page), given.pin == nil, !given.isBlank,
              !Agents.shared.sealed(given) else { return }

        settleNow()
        guard let current = pinPair(of: page.id), let index = pairs.firstIndex(of: current),
              let pageIndex = current.members.firstIndex(of: page.id) else { return }
        var next = current
        var order = current.members
        order.insert(given.id, at: pageIndex + (leading ? 0 : 1))
        next.arrange(order)
        if parked { next.park(given.id, at: parkingSlot) }
        pin(given, with: order)

        // A visible addition brings previously put-down panes back. A shelf
        // addition keeps the current view and adds only the new parked pane.
        if !parked {
            for id in current.members { tab(id: id)?.pairRest = false }
        }
        given.pairRest = false

        var row = tabs.filter { $0.id != given.id }
        guard let at = row.firstIndex(where: { $0.id == page.id }) else { return }
        row.insert(given, at: at + (leading ? 0 : 1))

        cancelTabEdit()
        editing = false
        typed = ""
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            splitBook.keeping = true
            splitBook.staging = true
            pairs[index] = next
            lay(row)
            if !parked { activeID = given.id }
            splitBook.keeping = false
            splitBook.staging = false
            restage()
        }
        if !parked {
            if !given.wake() { given.revive() }
            given.touch()
            wakeVisiblePanes(of: given)
        }
        folderBook.refresh()
        writeSession(now: true)
    }

    /// A member added to or substituted into a pinned split is a pin too.
    /// Recompute the shared identity for the complete resulting group.
    private func pin(_ pane: Tab, with members: [Tab.ID]) {
        pane.pin = pane.monogram
        pane.kept = false
        pane.nest = nil
        pane.carriedFrom = nil
        pane.carriedPage = nil
        let shared = showsShared(spaceID) && members.allSatisfy { id in
            guard let member = id == pane.id ? pane : tab(id: id) else { return false }
            return Browser.sharable(member)
        }
        for id in members {
            guard let member = id == pane.id ? pane : tab(id: id) else { continue }
            member.everywhere = shared ? (member.everywhere ?? member.id) : nil
        }
    }

    /// Move a visible pane within its split. The pair and tab row take the
    /// same order together so the live preview becomes the committed layout.
    private func reorderPane(_ id: Tab.ID, in group: Pair, at slot: Int) {
        guard let index = pairs.firstIndex(of: group), group.visible.contains(id) else { return }
        let remainingVisible = group.visible.filter { $0 != id }
        let destination = min(max(0, slot), remainingVisible.count)
        var order = group.members.filter { $0 != id }
        let insertion: Int
        if destination < remainingVisible.count, let next = order.firstIndex(of: remainingVisible[destination]) {
            insertion = next
        } else if let last = remainingVisible.last, let lastIndex = order.firstIndex(of: last) {
            insertion = lastIndex + 1
        } else {
            insertion = order.count
        }
        order.insert(id, at: insertion)
        guard order != group.members else { return }
        var next = group
        next.arrange(order)
        let positions = tabs.indices.filter { group.contains(tabs[$0].id) }
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        var row = tabs
        for (position, member) in zip(positions, order) {
            if let pane = byID[member] { row[position] = pane }
        }
        splitBook.keeping = true
        splitBook.staging = true
        pairs[index] = next
        lay(row)
        splitBook.keeping = false
        splitBook.staging = false
        restage()
        rememberSplit()
    }

    /// Reorder parked panes independently of the visible pane order.
    private func reorderParkedPane(_ id: Tab.ID, in group: Pair, at slot: Int) {
        guard let index = pairs.firstIndex(of: group), group.resting.contains(id) else { return }
        var order = group.resting.filter { $0 != id }
        order.insert(id, at: min(max(0, slot), order.count))
        guard order != group.resting else { return }
        var next = group
        next.minimized = order.first
        next.parked = order.count > 1 ? Array(order.dropFirst()) : nil
        pairs[index] = next
        rememberSplit()
    }

    /// Remove just one pane from a group, leaving it as a normal tab.
    func removePane(_ id: Tab.ID, from group: Pair) {
        settleNow()
        guard let index = pairs.firstIndex(of: group) else { return }
        var next = group
        let remaining = group.members.filter { $0 != id }
        if remaining.count >= 2 {
            next.unpark(id)
            next.arrange(remaining)
            pairs[index] = next
        } else {
            pairs.remove(at: index)
        }
        if activeID == id, let other = remaining.first(where: { !next.resting.contains($0) }) ?? remaining.first {
            activeID = other
        }
        restage()
        rememberSplit()
    }

    /// "Split with Current Tab": `other` beside the tab in front, on its
    /// right, and in front itself once the two have made room.
    ///
    /// The other half is put in first, where it will stand, under the page
    /// in front, which still has the whole width: its page is made its new
    /// size there, unseen. Then that page is held and draws its edge in to
    /// its half, in Core Animation, uncovering the other; and once it has
    /// stopped it is given its new size, once.
    func split(_ given: Tab, with page: Tab, leading: Bool = false, initialShare: CGFloat = 0.5, replacingOther: Bool = false, closingReplaced: Bool = false) {
        guard canCarry(given, beside: page) else { return }
        if let group = pair(of: page.id) {
            // Option has an unambiguous other half only in a visible pair.
            // Add always grows the split, and a parked pane keeps its place.
            if replacingOther, group.members.count == 2, group.resting.isEmpty {
                let id = group.other(than: page.id)
                let old = tab(id: id)
                let incoming = carried(given)
                replace(id, in: group, with: incoming)
                if closingReplaced, let old, pair(of: incoming.id)?.contains(page.id) == true,
                   pair(of: old.id) == nil { shut(old) }
            } else {
                appendPane(given, to: group, beside: page, leading: leading)
            }
            return
        }
        let other = carried(given)
        // A pin or a kept page in front stays where it is too: a copy of it
        // among today's makes the pair, as Arc does.
        let current = carried(page)
        let copied = current !== page
        // Let go into room already made: the page in front is in its half.
        if !copied, current.id == activeID, splitRoom == (leading ? .left : .right) {
            return splitIntoRoom(other, with: current, leading: leading, initialShare: initialShare)
        }
        previewSplit(nil, quick: true)
        Teach.shared.used(.split)
        if !copied, current.id != activeID { select(current) }
        cancelTabEdit()
        editing = false
        typed = ""
        splitBook.turns += 1
        let turn = splitBook.turns
        // Set as they are, not in a transaction of their own: in one,
        // SwiftUI drew the window at once from the first willSet here, the
        // rest not yet set, and took no notice of the writes after it. The
        // halves stayed where they had been, the column in the pair's look
        // after the pair had gone (frames_ab split, split-drags, 2026-10-17).
        // The same holds for the hold, the let-go and the settling below.
        if floating == other.id { land(home: true) }
        // The row first: a copy carried in (`carried`) has to be among the
        // tabs before its pair is, or keeping the pairs right drops it.
        lay(pairRow(other, with: current, leading: leading))
        pairs.append(leading ? Pair(first: other.id, second: current.id, share: initialShare) : Pair(first: current.id, second: other.id, share: initialShare))
        // The copy in front, whole for a frame, then it makes room.
        if copied { activeID = current.id }
        splitBook.frozen = false
        wide = current.id
        splitting = true
        restage()
        if !other.wake() { other.revive() }
        other.touch()
        folderBook.refresh()
        rememberSplit()
        splitBook.asked = CACurrentMediaTime()
        let go = { [self] in
            guard splitBook.turns == turn, wide != nil else { return }
            splitBook.moved = CACurrentMediaTime()
            wide = nil
            activeID = other.id
            settleSplit(turn)
        }
        // A frame on: the other half is put in and made its size under the
        // page in front, in a pass of its own, before anything moves.
        // Measured against waiting for it to draw first (as long as 550 ms,
        // WebKit draws late for a view that is covered) and against sizing
        // it before it is in the window (no quicker, a worse first frame),
        // this is the quickest to start, 33 ms.
        // Not before the other half has drawn there, though, at most
        // 120 ms: a pair made while the window's redraw was quick showed
        // it white for a frame (perf night 2026-10-16, frames_ab).
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
            guard let web = other.builtPage else { return go() }
            StageView.afterPageDrawing(web) { DispatchQueue.main.async { go() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { go() }
        }
    }

    /// The page in front laid out in the half it keeps, with its band, as
    /// a tab carried over it asks for room on `side`, or given the whole
    /// room back with nil (SplitDeck). The page is held in a pass of its
    /// own first; then the window is laid out where the room ends up, the
    /// band drawn there by SwiftUI and the page's outline and paper by
    /// Core Animation on the same curve, WebKit following the width shown,
    /// so the page reads at its new width before the tab is let go. A new
    /// side or a way back starts from wherever the last one has got to.
    /// Nothing is kept: no pair, nothing in the session, the tab in front
    /// the same.
    func previewSplit(_ side: Side?, quick: Bool = false) {
        guard splitRoomAsked != side || (side == nil && splitRoom != nil) else { return }
        splitRoomAsked = side
        splitRoomMoves += 1
        let move = splitRoomMoves
        var still = Transaction()
        still.disablesAnimations = true
        guard !quick, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            withTransaction(still) {
                splitPreview.room = side
                splitPreview.moving = false
            }
            return
        }
        let pace: Reshape.Pace = side == nil ? .unroom : .room
        if !splitRooming { withTransaction(still) { splitPreview.moving = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitRoomMoves == move else { return }
            Reshape.pace = pace
            let asked = CACurrentMediaTime()
            withAnimation(pace.animation) { splitPreview.room = side }
            // Let go a frame after the curves have run, counted from when
            // Core Animation was handed them: the page is then made its
            // own width, once, where it already shows. From the first hand
            // only: with the address bar up the half's band and page are
            // laid out on every frame of SwiftUI's curve, each pass carrying
            // the held page on afresh (`Reshape.carry`), and counted from
            // the last of those the page waited a second curve's length at
            // the width the last step left it, 11 points wide of its half,
            // and was made its width only on letting go (stress.py
            // bar-right, row 382).
            splitBook.roomBegun = nil
            @MainActor func arrive() {
                if splitBook.roomBegun == nil, Reshape.started >= asked { splitBook.roomBegun = Reshape.started }
                let begun = splitBook.roomBegun
                var left = (begun ?? asked) + pace.duration + 1.0 / 60 - CACurrentMediaTime()
                // Not handed yet: looked at again a frame on, so the first
                // hand is the one counted from.
                if begun == nil { left = min(left, 1.0 / 60) }
                guard left <= 0.002 || CACurrentMediaTime() - asked > 1 else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + left) { arrive() }
                    return
                }
                guard splitRoomMoves == move, splitRooming else { return }
                withTransaction(still) { splitPreview.moving = false }
                Reshape.pace = .reshape
            }
            DispatchQueue.main.async { arrive() }
        }
    }

    /// The pair made where the room for it already is: the page in front
    /// stays in the half it was shown in, at the width it has, and the
    /// other is put in beside it under the deck's card, which lands there.
    private func splitIntoRoom(_ other: Tab, with current: Tab, leading: Bool, initialShare: CGFloat) {
        Teach.shared.used(.split)
        cancelTabEdit()
        editing = false
        typed = ""
        splitBook.turns += 1
        let turn = splitBook.turns
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            if floating == other.id { land(home: true) }
            // The row first: a copy carried in (`carried`) has to be among the
            // tabs before its pair is, or keeping the pairs right drops it.
            lay(pairRow(other, with: current, leading: leading))
            pairs.append(leading ? Pair(first: other.id, second: current.id, share: initialShare) : Pair(first: current.id, second: other.id, share: initialShare))
            splitBook.frozen = false
            // The room is the pair's now; a curve still running goes on to
            // the same place, held until it has (`previewSplit`).
            splitPreview.room = nil
            splitRoomAsked = nil
            restage()
        }
        if !other.wake() { other.revive() }
        other.touch()
        folderBook.refresh()
        rememberSplit()
        splitBook.asked = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitBook.turns == turn, pair(of: other.id) != nil else { return }
            splitBook.moved = CACurrentMediaTime()
            withTransaction(still) { activeID = other.id }
        }
    }

    /// The page held for a change of shape let go of a frame after the
    /// change is drawn, and in any case after a second.
    private func settleSplit(_ turn: Int, then done: (() -> Void)? = nil) {
        let end = { [self] in
            guard splitBook.turns == turn, splitting else { return }
            done?()
            splitting = false
        }
        let quick = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let asked = CACurrentMediaTime()
        // A frame after the curves have run from when they were drawn, which
        // under load comes well after they were asked for; let go before,
        // the page is made its new size mid-way and jumps there. Never more
        // than two seconds in all.
        func check() {
            let begun = max(Reshape.started, asked)
            let left = begun + (quick ? 0 : Reshape.duration) + 1.0 / 30 - CACurrentMediaTime()
            guard left > 0.001, CACurrentMediaTime() - asked < 2 else { end(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { check() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (quick ? 1.0 / 30 : Reshape.duration + 1.0 / 30)) { check() }
    }

    /// Separate: the half in front takes the width again, growing over the
    /// other, which is let go once it is covered.
    func separate(_ pair: Pair? = nil, keeping kept: Tab.ID? = nil) {
        guard let pair = pair ?? stagePair ?? self.pair(of: activeID) else { return }
        let keep = kept ?? (pair.contains(activeID) ? activeID! : pair.first)
        // The half staying a pin's copy: the copy goes with the pair and the
        // pin, on the same page, is where you are, as in Arc.
        if let copy = tabs.first(where: { $0.id == keep }), let home = carriedHome(copy) {
            settleNow()
            pairs.removeAll { $0 == pair || ($0.first == pair.first && $0.second == pair.second) }
            rememberSplit()
            select(home)
            return
        }
        leave(pair, keeping: keep) { [self] in
            pairs.removeAll { $0 == pair || ($0.first == pair.first && $0.second == pair.second) }
        }
    }

    /// One half going, closed or separated, while the pair is on screen:
    /// the other is held, then grows to the whole width over the one going,
    /// and is made its new size once it has.
    func leave(_ pair: Pair, keeping keep: Tab.ID, change: @escaping () -> Void) {
        guard stagePair?.contains(keep) == true else {
            change()
            rememberSplit()
            return
        }
        splitBook.turns += 1
        let turn = splitBook.turns
        splitBook.frozen = true
        splitBook.departing = pair.other(than: keep)
        var removal = Transaction()
        removal.disablesAnimations = true
        withTransaction(removal) { restage() }
        splitting = true
        splitBook.pending = change
        splitBook.keep = keep
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitBook.turns == turn else { return }
            splitBook.pending = nil
            splitBook.keep = nil
            change()
            wide = keep
            if activeID != keep, let tab = tabs.first(where: { $0.id == keep }) {
                activeID = tab.id
            }
            restage()
            rememberSplit()
            settleSplit(turn) { [self] in
                splitBook.frozen = false
                splitBook.departing = nil
                wide = nil
                restage()
            }
        }
    }

    /// A change of shape cut short: another tab picked, or one closed,
    /// while a pair came together or apart. What it was doing is done at
    /// once, and its later steps find they are no longer wanted; left to
    /// run, the stage kept the pair it was leaving, and the page area stood
    /// empty until it was over.
    func settleNow() {
        guard splitBook.frozen || wide != nil || splitting || splitBook.pending != nil else { return }
        splitBook.turns += 1
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            let change = splitBook.pending
            let keep = splitBook.keep
            splitBook.pending = nil
            splitBook.keep = nil
            splitBook.departing = nil
            change?()
            // The half closed was the one in front: the one staying is,
            // as the unhurried way has it.
            if let keep, !tabs.contains(where: { $0.id == activeID }), tabs.contains(where: { $0.id == keep }) {
                activeID = keep
            }
            splitBook.frozen = false
            wide = nil
            splitting = false
            restage()
        }
    }

    /// The command in ⌘T's list: from an empty private tab, the page it was
    /// opened from on the left and this tab, still asking for an address,
    /// on the right; from a page, the field, asking for the half beside it:
    /// the pair comes with the place it is for, never with an empty half.
    func splitView() {
        guard let active, pair(of: active.id) == nil else { return }
        // Asked for where it can't be had: why, in the corner, rather
        // than nothing at all.
        if let reason = splitRefusal(active) {
            announce(reason, mark: "rectangle.split.2x1")
            return
        }
        Teach.shared.used(.split)
        if active.isBlank, let neighbor = splitNeighbor {
            // The page it came from on the left, this tab on the right and
            // still in front, still asking. Nothing on screen changes shape:
            // an empty tab has no page to hold.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                var row = tabs.filter { $0.id != active.id }
                let at = (row.firstIndex { $0.id == neighbor.id } ?? row.count - 1) + 1
                row.insert(active, at: at)
                pairs.append(Pair(first: neighbor.id, second: active.id))
                lay(row)
                splitBook.frozen = false
                restage()
            }
            if !neighbor.wake() { neighbor.revive() }
            rememberSplit()
            return
        }
        // A pin too: a copy of its page makes the pair (`carried`).
        openFresh(.split)
    }

    /// Why Split View can't be had for this page in front, as the corner
    /// says it; nil when it can.
    func splitRefusal(_ page: Tab) -> String? {
        if !splitFits { return "Window is too narrow for Split View" }
        if page.isBlank { return splitNeighbor == nil ? "Open another tab to use Split View" : nil }
        if page.bench || folderBook.theirs(page) || Agents.shared.sealed(page) { return "Split View isn’t available for this tab" }
        return nil
    }

    /// Whether the page in front can take a half: as `canPlace`, or a pin,
    /// whose copy goes in while it stays in the grid (`carried`).
    func canHost(_ page: Tab) -> Bool {
        if let _ = pair(of: page.id) { return !page.bench && !folderBook.theirs(page) }
        return canPlace(page) || (page.pin != nil && !page.bench && !folderBook.theirs(page)
            && pair(of: page.id) == nil && page.address != nil && tabs.contains { $0.id == page.id })
    }

    /// Whether Split View's field can put this open tab beside the page:
    /// a loose tab of yours, here, or in another window of this space that
    /// Move Tab Here would bring over. Not the page itself, a pin, one in a
    /// pair or a folder, nor Yab's own work out of sight.
    func splitTakes(_ tab: Tab) -> Bool {
        guard let page = active, !page.isBlank, canHost(page), splitFits, tab.id != page.id,
              !tab.isBlank, tab.address != nil, !Agents.shared.sealed(tab) else { return false }
        if tabs.contains(where: { $0.id == tab.id }) { return canCarry(tab, beside: page) }
        guard let owner = BrowserWindows.shared.owner(of: tab.id)?.browser, owner.spaceID == spaceID else { return false }
        return tab.pin == nil && !tab.bench && !tab.shy && !tab.onCall
            && owner.partner(of: tab) == nil && owner.folderBook.place(of: tab) == nil
    }

    /// Split View's field, given a tab already open: that tab beside the
    /// page, brought over first from another window, quietly, the page
    /// staying in front until the pair comes in.
    func splitBeside(_ page: Tab, with tab: Tab, replacingOther: Bool = false, closingReplaced: Bool = false) {
        if !tabs.contains(where: { $0.id == tab.id }) {
            guard let owner = BrowserWindows.shared.owner(of: tab.id)?.browser,
                  BrowserWindows.shared.move(tab, from: owner, to: self, announce: false, selecting: false) else { return }
        }
        guard canCarry(tab, beside: page) else { return select(tab) }
        split(tab, with: page, replacingOther: replacingOther, closingReplaced: closingReplaced)
    }

    // MARK: - ⌥-click on a tab

    /// What a click on a tab's row does with the keys held: ⇧ picks the run
    /// to it, ⌘ picks it alone, ⌥ puts it beside the page in front, ⌥⇧ with
    /// Settings › Tabs' switch on (`groups`) puts it in a folder with the
    /// page in front, as Dia's ⌥⇧-click (groupClick).
    enum RowClick: Equatable { case open, extend, gather, split, group }

    nonisolated static func rowClick(_ flags: NSEvent.ModifierFlags, groups: Bool = false) -> RowClick {
        let held = flags.intersection(.deviceIndependentFlagsMask)
        if groups, held.contains(.shift), held.contains(.option), !held.contains(.command) { return .group }
        if held.contains(.shift) { return .extend }
        if held.contains(.command) { return .gather }
        if held.contains(.option) { return .split }
        return .open
    }

    /// Where ⌥-click puts a tab: nowhere if it is the page in front; beside
    /// it; or, the page in front being half of a pair already, in place of
    /// its other half, which stays a tab just after the pair. Clicking
    /// the other half itself brings it to the front.
    enum SplitClick: Equatable { case nothing, open, beside, instead(Tab.ID) }

    nonisolated static func splitClick(clicked: Tab.ID, current: Tab.ID?, partner: Tab.ID?) -> SplitClick {
        guard let current else { return .open }
        if clicked == current { return .nothing }
        guard let partner else { return .beside }
        return clicked == partner ? .open : .instead(partner)
    }

    /// A sidebar Option-click adds a pane. The address field can instead
    /// replace the other visible pane. Kept tabs are carried as copies.
    func splitClick(_ tab: Tab, replacingOther: Bool = false, closingReplaced: Bool = false) {
        guard let current = active, splitFits, !Agents.shared.sealed(tab) else { return select(tab) }
        switch Self.splitClick(clicked: tab.id, current: current.id, partner: pair(of: current.id)?.other(than: current.id)) {
        case .nothing:
            return
        case .open:
            select(tab)
        case .beside:
            guard canCarry(tab, beside: current) else { return select(tab) }
            split(tab, with: current)
        case .instead:
            guard canCarry(tab, beside: current) else { return select(tab) }
            split(tab, with: current, replacingOther: replacingOther, closingReplaced: closingReplaced)
        }
    }

    /// ⌥-click on a link: its page opens beside the one it was clicked in,
    /// as ⌥-click on a tab puts that tab there; in a pair already, in place
    /// of the other half. Where no pair can be made, a tab after the page,
    /// as ⌘-click.
    func splitLink(_ url: URL, from source: Tab?) {
        guard let source, splitFits, !source.bench, !folderBook.theirs(source),
              tabs.contains(where: { $0 === source }) else {
            openBeside(url, from: source, foreground: false)
            return
        }
        if source.id != activeID { select(source) }
        let opened = open(url, foreground: false, from: source, linked: true)
        split(opened, with: source, replacingOther: true)
    }

    /// Whether ⌥↩ in the field would put a place beside the page in
    /// front, for the row's actions in ⌘K's list to offer it.
    var splitsBeside: Bool {
        guard let page = active, !page.isBlank, splitFits, splitRefusal(page) == nil else { return false }
        return canHost(page)
    }

    @discardableResult
    func splitOpen(_ url: URL, beside page: Tab?, replacingOther: Bool = false, closingReplaced: Bool = false) -> Bool {
        guard let page, !page.isBlank, splitFits, splitRefusal(page) == nil, canHost(page),
              tabs.contains(where: { $0 === page }) else { return false }
        let opened = open(url, foreground: false, from: page)
        if canCarry(opened, beside: page) { split(opened, with: page, replacingOther: replacingOther, closingReplaced: closingReplaced) } else { select(opened) }
        return true
    }

    // MARK: - a tab let go over the pages (SplitDeck)

    func dropSplit(_ tab: Tab, _ drop: SplitDeck.Drop) {
        if case .park(_) = drop, stagePair?.visible.contains(tab.id) == true {
            // Keep the live drag layout until the pane flight takes over.
        } else {
            splitPreview.clearDrag()
        }
        switch drop {
        case .detach:
            detachPane(tab.id)
        case .park(let slot):
            // The shelf still exists with a single visible pane and no stage pair.
            if let pair = pair(of: activeID), pair.resting.contains(tab.id) {
                reorderParkedPane(tab.id, in: pair, at: slot)
            } else if let pair = stagePair, pair.visible.contains(tab.id) {
                if !minimizePane(tab.id, at: slot, from: SplitDeck.shared.parkingDropFrame) {
                    // A refused drop has no flight completion to reveal its stage.
                    splitPreview.clearDrag()
                    splitShots[tab.id] = nil
                }
            } else if let pair = stagePair, !pair.contains(tab.id), let page = active,
               canCarry(tab, beside: page) {
                appendPane(tab, to: pair, beside: page, leading: false, parked: true, parkingSlot: slot)
            } else {
                minimizePane(tab.id, at: slot)
            }
        case .insert(let slot):
            if let pair = stagePair, pair.visible.contains(tab.id) {
                reorderPane(tab.id, in: pair, at: slot)
            } else if let pair = stagePair, !pair.contains(tab.id), canCarry(tab, beside: active ?? tab),
               !pair.visible.isEmpty {
                let index = min(max(0, slot), pair.visible.count)
                let neighbor = pair.visible[min(index, pair.visible.count - 1)]
                if let page = self.tab(id: neighbor) {
                    appendPane(tab, to: pair, beside: page, leading: index < pair.visible.count)
                }
            } else {
                restorePane(tab.id, at: slot)
            }
        case .open:
            // Over the middle of the page: that tab, in front, as a click on
            // its row would, as Arc does.
            select(tab)
        case .beside(let side):
            guard let current = active else { return }
            split(tab, with: current, leading: side == .left)
        case .instead(let id):
            guard let pair = stagePair, pair.contains(id) else { return }
            if pair.contains(tab.id) {
                swapPanes(tab.id, id)
            } else {
                // A pin stays in the grid: a copy of its page takes the half.
                replace(id, in: pair, with: tab.pin != nil ? carried(tab) : tab)
            }
        case .swap:
            guard let pair = stagePair, pair.contains(tab.id) else { SplitDeck.shared.land(); return }
            swapHalves(pair)
        case .chat:
            // Over the chat's column: the tab goes with the next message,
            // as one dragged there from another window would (ChatColumn.take).
            chatAttach.add(.tab(tab.id), chat: chatHistory ? nil : Chats.shared.chat(chatID), browser: self)
            chatFocus += 1
        }
        // The card lands as the half now made, or steps aside.
        SplitDeck.shared.land()
    }

    /// Detaching the only visible pane brings the most recently parked
    /// one back first. A background split must not take focus.
    private func detachPane(_ id: Tab.ID) {
        settleNow()
        guard let group = pair(of: id) else { return }
        if group.visible == [id], let recent = group.resting.last,
           let index = pairs.firstIndex(of: group), let pane = tab(id: recent) {
            pairs[index].unpark(recent)
            splitShots[recent] = nil
            if activeID == id {
                if !pane.wake() { pane.revive() }
                activeID = recent
            }
        }
        if let current = pair(of: id) { removePane(id, from: current) }
    }

    /// The two halves change places, each keeping its width: the divider
    /// comes to where the other's share puts it. Both pages are held first,
    /// in a pass of their own, then each is carried to its new place and its
    /// outline drawn there by Core Animation (see `Reshape`), as cards
    /// regrouped travel to their slots; each is made its new width once, when
    /// that is over.
    func swapHalves(_ pair: Pair) {
        swapPanes(pair.first, pair.second)
    }

    func swapPanes(_ first: Tab.ID, _ second: Tab.ID) {
        guard first != second, let pair = stagePair, pair.contains(first), pair.contains(second) else { return }
        settleNow()
        // Move the live card as one surface. Moving only the WebKit layer
        // leaves its SwiftUI band at the destination while the page travels.
        if let window = BrowserWindows.shared.window(for: self),
           let a = tabs.firstIndex(where: { $0.id == first }),
           let b = tabs.firstIndex(where: { $0.id == second }) {
            let cards = PeekSurfaceView.inWindow(window)
            let origins = cards.mapValues { $0.convert($0.bounds.origin, to: nil) }
            if origins[first] != nil, origins[second] != nil {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) {
                    var row = tabs
                    row.swapAt(a, b)
                    lay(row)
                }
                rememberSplit()
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window else { return }
                    window.contentView?.layoutSubtreeIfNeeded()
                    let current = PeekSurfaceView.inWindow(window)
                    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
                    for id in [first, second] {
                        guard let card = current[id], let parent = card.superview,
                              let layer = card.layer, let old = origins[id] else { continue }
                        let from = parent.convert(old, from: nil)
                        let to = card.frame.origin
                        let p = parent.convertToLayer(from)
                        let q = parent.convertToLayer(to)
                        let offset = CGPoint(x: p.x - q.x, y: p.y - q.y)
                        if abs(offset.x) > 0.5 || abs(offset.y) > 0.5 {
                            Reshape.carry(layer, by: offset)
                        }
                    }
                    _ = self
                }
                return
            }
        }
        // Carried by the deck, pictures of the two over pages laid out at
        // once: no hold, no pass to hold them and none to let go.
        if SplitDeck.shared.canCarrySwap, let a = tabs.firstIndex(where: { $0.id == first }),
           let b = tabs.firstIndex(where: { $0.id == second }) {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                var row = tabs
                row.swapAt(a, b)
                lay(row)
            }
            rememberSplit()
            return
        }
        splitBook.turns += 1
        let turn = splitBook.turns
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { splitting = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitBook.turns == turn, let a = tabs.firstIndex(where: { $0.id == first }),
                  let b = tabs.firstIndex(where: { $0.id == second }) else {
                withTransaction(still) { splitting = false }
                return
            }
            withTransaction(still) {
                // Taken past each other in the row: keepPairs turns the pair
                // round to match, first for second and the share with them.
                var row = tabs
                row.swapAt(a, b)
                lay(row)
            }
            rememberSplit()
            settleSplit(turn)
        }
    }

    /// `tab` in place of the half `id`, and in front: the half it takes
    /// stays a tab, just after the pair in the row.
    func replace(_ id: Tab.ID, in pair: Pair, with tab: Tab) {
        if pinPair(of: id) == pair {
            replacePinnedPane(id, in: pair, with: tab)
            return
        }
        if pair.members.count > 2 {
            guard let index = pairs.firstIndex(of: pair), let old = tabs.first(where: { $0.id == id }),
                  canPlace(tab) || !tabs.contains(where: { $0.id == tab.id }) else { return }
            settleNow()
            var row = tabs.filter { $0.id != tab.id }
            guard let at = row.firstIndex(where: { $0.id == id }) else { return }
            row[at] = tab
            let last = row.lastIndex { pair.contains($0.id) || $0.id == tab.id } ?? at
            row.insert(old, at: last + 1)
            var next = pair
            next.unpark(id)
            next.arrange(pair.members.map { $0 == id ? tab.id : $0 })
            splitBook.keeping = true
            splitBook.staging = true
            pairs[index] = next
            lay(row)
            activeID = tab.id
            splitBook.keeping = false
            splitBook.staging = false
            restage(from: id)
            if !tab.wake() { tab.revive() }
            tab.touch()
            rememberSplit()
            return
        }
        // A copy of a pin or a kept page (`carried`) is not in the row yet.
        let copy = tab.pin == nil && !tabs.contains { $0.id == tab.id }
        guard canPlace(tab) || copy, let index = pairs.firstIndex(of: pair),
              let old = tabs.first(where: { $0.id == id }) else { return }
        settleNow()
        cancelTabEdit()
        editing = false
        typed = ""
        let partner = pair.other(than: id)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            if floating == tab.id { land(home: true) }
            // One place for the pair, the kept or filed one's (pairRow).
            if let mate = tabs.first(where: { $0.id == partner }) {
                let (anchor, moving) = (tab.kept || tab.nest != nil) && !(mate.kept || mate.nest != nil) ? (tab, mate) : (mate, tab)
                moving.nest = anchor.nest
                moving.kept = anchor.kept
            }
            var row = tabs.filter { $0.id != tab.id && $0.id != id }
            guard let at = row.firstIndex(where: { $0.id == partner }) else { return }
            let first = pair.first == id
            row.insert(tab, at: first ? at : at + 1)
            row.insert(old, at: at + 2)
            var next = pair
            if first { next.first = tab.id } else { next.second = tab.id }
            if let size = next.sizes?.removeValue(forKey: id) { next.sizes?[tab.id] = size }
            // The row and the pair set together: either alone, keepPairs
            // would put the other right by moving tabs about.
            splitBook.keeping = true
            splitBook.staging = true
            pairs[index] = next
            lay(row)
            activeID = tab.id
            splitBook.keeping = false
            splitBook.staging = false
            // The new half takes the stage of the one it replaces.
            restage(from: id)
        }
        if !tab.wake() { tab.revive() }
        tab.touch()
        rememberSplit()
    }

    /// Replacing a pane of a pinned split keeps both the group and the new
    /// page pinned. The old pin leaves the group as its own pin.
    private func replacePinnedPane(_ id: Tab.ID, in pair: Pair, with tab: Tab) {
        // `split` has already checked the source tab before `carried` made
        // this copy. It is not in the row yet, so `canCarry` cannot accept it.
        let copy = tab.pin == nil && !tabs.contains { $0.id == tab.id }
        guard pinPair(of: id) == pair, let old = self.tab(id: id),
              tab.id != id, tab.pin == nil, (copy || canCarry(tab, beside: old)),
              !tab.isBlank, !Agents.shared.sealed(tab) else { return }
        settleNow()
        guard let current = pinPair(of: id), let index = pairs.firstIndex(of: current),
              let currentOld = self.tab(id: id) else { return }

        var next = current
        next.unpark(id)
        if let size = next.sizes?.removeValue(forKey: id) { next.sizes?[tab.id] = size }
        let members = current.members.map { $0 == id ? tab.id : $0 }
        next.arrange(members)
        pin(tab, with: members)
        currentOld.pairRest = false

        var row = tabs.filter { $0.id != tab.id }
        guard let at = row.firstIndex(where: { $0.id == id }) else { return }
        row[at] = tab
        let last = row.lastIndex { next.contains($0.id) } ?? at
        row.insert(currentOld, at: last + 1)

        cancelTabEdit()
        editing = false
        typed = ""
        splitBook.keeping = true
        splitBook.staging = true
        pairs[index] = next
        lay(row)
        activeID = tab.id
        splitBook.keeping = false
        splitBook.staging = false
        restage(from: id)
        if !tab.wake() { tab.revive() }
        tab.touch()
        wakeVisiblePanes(of: tab)
        folderBook.refresh()
        writeSession(now: true)
    }

    /// The action on a pane's cross, as chosen in Tabs settings.
    func splitCross(_ id: Tab.ID) {
        guard let tab = tab(id: id), pair(of: id) != nil else { return }
        switch SplitCrossAction.read(in: Store.settings) {
        case .remove:
            leaveSplit(id)
        case .close:
            closeSplitPane(id)
        }
    }

    /// The split pane's × closes only that tab, including when the split is
    /// pinned or kept. ⌘W uses the group close path separately.
    private func closeSplitPane(_ id: Tab.ID) {
        guard let tab = tab(id: id), pair(of: id) != nil else { return }
        shut([tab], thenClose: { [weak self, weak tab] _ in
            guard let self, let tab, self.tab(id: id) === tab,
                  let splitMembers = self.pair(of: id)?.members else { return }
            if let sheet = tab.routineSheet { Routines.shared.cancelDraft(sheet.routine.id) }
            self.finishClosingSplitPane(tab, members: splitMembers)
        })
    }

    private func finishClosingSplitPane(_ tab: Tab, members splitMembers: [Tab.ID]) {
        let id = tab.id
        splitHint.leaving = nil
        detachPane(id)
        if tab.pin != nil { unpin(tab) }
        if tab.kept {
            discard([tab], rekept: true, splitMembers: splitMembers)
        } else {
            close(tab, splitMembers: splitMembers)
        }
    }

    /// Separate a pane without closing its tab.
    func leaveSplit(_ id: Tab.ID) {
        guard let pair = pair(of: id) else { return }
        splitHint.leaving = nil
        if pair.members.count > 2 {
            detachPane(id)
            return
        }
        separate(pair, keeping: pair.other(than: id))
    }

    /// A click in the half that isn't in front: that half is.
    func focus(_ tab: Tab) {
        guard tab.id != activeID, stagePair?.contains(tab.id) == true else { return }
        cancelTabEdit()
        dropChoice()
        if editing {
            editing = false
            typed = ""
        }
        activeID = tab.id
        tab.touch()
    }

    /// Every visible pane brought to the front needs its page. Parked panes
    /// stay asleep until restored.
    func wakeVisiblePanes(of tab: Tab) {
        guard let group = pair(of: tab.id) else { return }
        for id in group.visible where id != tab.id {
            guard let other = self.tab(id: id), !other.pairRest else { continue }
            if !other.wake() { other.revive() }
            other.touch()
        }
    }

    // MARK: - the divider

    func beginSplitDrag() {
        splitDrag.armed = false
        splitDrag.waiting = nil
        guard !Browser.splitLive else { splitDrag.armed = true; return }
        splitHeld = true
        // Held in a pass of its own before anything moves, as for ⇧⌘S.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitHeld else { return }
            splitDrag.armed = true
            // Moved by layers from here on, if the pages can be: SwiftUI is
            // left where it is until the hand lets go.
            if SplitRule.shared.begin(self) {
                splitDrag.ruled = true
                if let waiting = splitDrag.waiting { SplitRule.shared.move(to: waiting) }
                return
            }
            if let waiting = splitDrag.waiting { splitDrag.share = waiting }
        }
    }

    func dragSplit(to share: CGFloat) {
        let share = Pair.held(share, in: splitBook.room)
        if splitDrag.ruled {
            splitDrag.waiting = share
            SplitRule.shared.move(to: share)
        } else if splitDrag.armed {
            if splitDrag.share != share { splitDrag.share = share }
            if Browser.splitLive, let pair = stagePair { setShare(share, of: pair) }
        } else {
            splitDrag.waiting = share
        }
    }

    /// Let go: the share kept, and the two pages made their new widths,
    /// once, a frame after the last move was drawn.
    ///
    /// The share and the hold are set outside a transaction. Set in one,
    /// SwiftUI drew the window at once from the first willSet, restage's
    /// `stagePair`, before it held the new share, and took no notice of
    /// the writes after it: the halves stayed at the share before, the
    /// pages at the new one (frames_ab split-drags, 11 drags of 12).
    func endSplitDrag() {
        if let share = splitDrag.share ?? splitDrag.waiting, let pair = stagePair {
            setShare(share, of: pair)
        }
        splitDrag.grabbed = nil
        splitDrag.armed = false
        splitDrag.waiting = nil
        let ruled = splitDrag.ruled
        if ruled { SplitRule.shared.end() }
        DispatchQueue.main.async { [self] in
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                splitDrag.share = nil
                if ruled { splitDrag.ruled = false }
            }
            splitHeld = false
        }
    }

    /// A double-click on the divider: halves again, drawn there as the
    /// halves are when a pair comes together.
    func equalizeSplit() {
        guard let pair = stagePair, wide == nil, abs(pair.share - 0.5) > 0.001 else { return }
        splitBook.turns += 1
        let turn = splitBook.turns
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { splitting = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [self] in
            guard splitBook.turns == turn, let pair = stagePair else { return }
            withTransaction(still) { setShare(0.5, of: pair) }
            settleSplit(turn)
        }
    }

    private func setShare(_ share: CGFloat, of pair: Pair) {
        guard let index = pairs.firstIndex(where: { $0.first == pair.first && $0.second == pair.second }) else { return }
        pairs[index].setTwoShare(share)
        stagePair = pairs[index]
        rememberSplit()
    }

    func finishManySplit(_ sizes: [CGFloat]?, panes: [Tab.ID]) {
        if let sizes, sizes.count == panes.count, sizes.allSatisfy({ $0.isFinite && $0 > 0 }),
           let pair = stagePair, pair.visible == panes,
           let index = pairs.firstIndex(where: { $0.first == pair.first && $0.second == pair.second }) {
            pairs[index].setVisibleSizes(sizes)
            stagePair = pairs[index]
            rememberSplit()
        }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { splitDrag.many = nil }
        splitHeld = false
    }

    /// For measuring: the pages made their new widths on every move of the
    /// divider, as a browser without the hold would (`split.drag` = live).
    /// Read once, and only in a test world: it is asked on every move.
    static var splitLive = Store.testing && Store.settings.string(forKey: "split.drag") == "live"

    // MARK: - how narrow the window goes

    /// With a pair on screen the window goes no narrower than two halves
    /// and whatever stands round them, the column, the insets; with none,
    /// as narrow as ever. Never wider than it is: a pair brought back into
    /// a window too narrow for it, or the column let out, halves the page
    /// it has, and the window is not pulled out from under the hand.
    /// Measured on this browser's own window: the active one, wider, gave
    /// a window behind it a least width over its own, and SwiftUI widened
    /// it from inside the window's layout, which AppKit stops with an
    /// exception (crash #35).
    func floorWindow() {
        var floor = Self.narrowestWindow
        let room = splitBook.place.width
        if stagePair != nil, room > 0, let window = BrowserWindows.shared.window(for: self) ?? Links.window {
            let width = window.contentRect(forFrameRect: window.frame).width
            floor = max(floor, min(width, width - room + Pair.room))
        }
        if windowFloor != floor { windowFloor = floor }
        applyWindowFloorSoon()
    }

    /// The content measured a new least size (WindowFloorLayout).
    func noteContentFloor(_ size: CGSize) {
        guard size != contentFloor else { return }
        contentFloor = size
        applyWindowFloorSoon()
    }

    /// The window's least size is Yab's to give it, on a turn of the run
    /// loop of its own: given by SwiftUI from inside a layout pass, it
    /// reshaped a full-screen window's tile in the middle of the screen
    /// being unlocked, and AppKit's full-screen toolbar threw (crash #96).
    /// A window in full screen can't be resized; it gets its least size as
    /// it leaves (BrowserWindows.register).
    func applyWindowFloorSoon() {
        guard !floorSoon else { return }
        floorSoon = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            floorSoon = false
            applyWindowFloor()
        }
    }

    func applyWindowFloor() {
        guard let window = BrowserWindows.shared.window(for: self), !window.styleMask.contains(.fullScreen) else { return }
        let least = Self.leastWindow(floor: windowFloor, content: contentFloor)
        if window.contentMinSize != least { window.contentMinSize = least }
    }

    /// The window's least content size: the pair's floor, the content's own
    /// least, and never under the narrowest window or `leastHeight`.
    nonisolated static func leastWindow(floor: CGFloat, content: CGSize) -> CGSize {
        CGSize(width: max(narrowestWindow, floor, content.width).rounded(.up),
               height: max(leastHeight, content.height).rounded(.up))
    }

    /// The widest the column can stand docked beside the pair on screen
    /// and leave both halves their least: without a pair, any width.
    var columnMost: CGFloat {
        guard stagePair != nil, splitBook.place.width > 0 else { return .infinity }
        return splitBook.place.width + sideShown - Pair.room
    }

    /// The window's own least width, without a pair (see YabApp).
    nonisolated static let narrowestWindow: CGFloat = 640
    /// And its least height.
    nonisolated static let leastHeight: CGFloat = 420

    // MARK: - which half a click is in

    /// Clicks are watched only while two halves are on screen: a click in
    /// the one not in front brings it to the front, and goes on to the page.
    private func watchHalves() {
        if stagePair != nil, splitBook.clicks == nil {
            splitBook.clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .keyUp]) { [weak self] event in
                MainActor.assumeIsolated {
                    if event.type == .leftMouseUp || event.type == .keyUp { self?.readSplitClip(event) }
                    else { self?.clicked(event) }
                }
                return event
            }
        } else if stagePair == nil, let clicks = splitBook.clicks {
            NSEvent.removeMonitor(clicks)
            splitBook.clicks = nil
            splitBook.frames = [:]
        }
    }

    /// Read after the renderer has handled the mouse or keyboard selection.
    private func readSplitClip(_ event: NSEvent) {
        guard splitShown, let pair = stagePair, let window = event.window,
              window === BrowserWindows.shared.window(for: self) ?? Links.window else { return }
        let source: Tab?
        if event.type == .keyUp {
            source = active
        } else if let content = window.contentView {
            var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
            var id: Tab.ID?
            while let here = view {
                if let stage = here as? StageView { id = stage.shows; break }
                view = here.superview
            }
            source = id.flatMap { tab(id: $0) }
        } else { source = nil }
        guard let source, pair.visible.contains(source.id), !source.hasNativePage else { return }
        let notes = pair.visible.compactMap { tab(id: $0)?.note }
        guard !notes.isEmpty else { return }
        splitBook.clipTurn += 1
        let turn = splitBook.clipTurn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak source] in
            guard let self, let source, self.splitBook.clipTurn == turn,
                  self.stagePair?.contains(source.id) == true else { return }
            self.selectionCommands.peek(on: source) { [weak self, weak source] snap in
                guard let self, let source, self.splitBook.clipTurn == turn,
                      let current = self.stagePair, current.visible.contains(source.id) else { return }
                let target = current.visible.compactMap { self.tab(id: $0)?.note }.first
                let clip = snap.map { NoteClip(text: $0.text, url: $0.url, title: $0.title) }
                for note in current.visible.compactMap({ self.tab(id: $0)?.note }) {
                    note.incomingClip = note === target ? clip : nil
                }
            }
        }
    }

    /// Only a click that lands on a half's page itself: the view hit is
    /// that page's stage or inside it. Whatever floats over the halves, the
    /// find bar, a notice, the downloads, the field's list, the column out
    /// over the page, is its own business, wherever it stands.
    private func clicked(_ event: NSEvent) {
        guard splitShown, let window = event.window, window === Links.window,
              !splitBook.paneFlight.shieldsGroupDoorClick(event, in: window),
              let content = window.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return }
        var view: NSView? = hit
        var id: Tab.ID?
        var nativeCard = false
        while let here = view {
            if let stage = here as? StageView { id = stage.shows; break }
            // Notes are native content inside the card, without a web stage.
            if let card = here as? PeekCardView, let carrier = card.superview as? PeekSurfaceView {
                id = carrier.tabID
                nativeCard = true
                break
            }
            view = here.superview
        }
        guard let id, id != activeID,
              stagePair?.contains(id) == true, let tab = tabs.first(where: { $0.id == id }),
              !nativeCard || tab.note != nil else { return }
        focus(tab)
    }

    func rememberSplit() {
        rememberSession()
    }

    /// Reorder a whole group, including panes on the shelf.
    func reorderSplit(containing id: Tab.ID, order: [Tab.ID]) -> Bool {
        guard let group = pair(of: id), order.count == group.members.count,
              Set(order) == Set(group.members) else { return false }
        let byID = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        guard order.allSatisfy({ byID[$0] != nil }) else { return false }
        settleNow()
        var row = tabs
        let slots = row.indices.filter { group.contains(row[$0].id) }
        for (slot, pane) in zip(slots, order) { row[slot] = byID[pane]! }
        lay(row)
        rememberSplit()
        return pair(of: id)?.members == order
    }

    func resizeSplit(containing id: Tab.ID, share: CGFloat) -> Bool {
        guard share.isFinite, (Pair.least...Pair.most).contains(share),
              let index = pairs.firstIndex(where: { $0.contains(id) && $0.members.count == 2 }) else { return false }
        settleNow()
        pairs[index].setTwoShare(share)
        restage()
        rememberSplit()
        return true
    }
}

/// The room the stages stand in: one stage over the whole of it, or two
/// halves and the divider between, by the share.
struct SplitLayout: Layout {
    var share: CGFloat
    /// Room made beside a lone page (SplitPreview): the side the carried
    /// tab would take; the page is placed in the other.
    var room: Side? = nil
    var panes: [Tab.ID] = []
    var sizes: [CGFloat] = []

    struct Place: LayoutValueKey {
        static let defaultValue: Side = .whole
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if panes.count > 2 {
            ManySplitLayout(count: panes.count, sizes: sizes).placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
            return
        }
        for view in subviews {
            if panes.count == 1, view[ManySplitLayout.Pane.self] == 0,
               view[Place.self] != .gap {
                view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
                continue
            }
            var side = view[Place.self]
            if let room, side == .whole, subviews.count == 1 { side = room == .left ? .right : .left }
            if panes.count == 2, side != .gap {
                side = view[ManySplitLayout.Pane.self] == 0 ? .left : .right
            }
            let frame = frame(for: side, in: bounds)
            view.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    func frame(for side: Side, in bounds: CGRect) -> CGRect {
        // SwiftUI also places children while finding the window's minimum
        // size. That room can be narrower than the divider, including zero;
        // never hand the page a negative width during those measurements.
        let gap = min(Pair.gap, bounds.width)
        let available = bounds.width - gap
        let left = min(available, Pair.left(in: bounds.width, share: share))
        switch side {
        case .whole: return bounds
        case .left: return CGRect(x: bounds.minX, y: bounds.minY, width: left, height: bounds.height)
        case .right: return CGRect(x: bounds.minX + left + gap, y: bounds.minY, width: available - left, height: bounds.height)
        case .gap: return CGRect(x: bounds.minX + left, y: bounds.minY, width: gap, height: bounds.height)
        }
    }
}

/// Panes and dividers in a group of three or more.
struct ManySplitLayout: Layout {
    struct Pane: LayoutValueKey { static let defaultValue = 0 }
    struct Divider: LayoutValueKey { static let defaultValue: Int? = nil }
    var count: Int
    var sizes: [CGFloat] = []

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let n = max(1, count)
        let frames = Self.frames(in: bounds, count: n, sizes: sizes)
        let gap = min(Pair.gap, bounds.width / CGFloat(max(1, n - 1)))
        for view in subviews {
            if let divider = view[Divider.self], divider >= 0, divider < n - 1 {
                let frame = frames[divider]
                view.place(at: CGPoint(x: frame.maxX, y: bounds.minY),
                           proposal: ProposedViewSize(width: gap, height: bounds.height))
                continue
            }
            let index = min(n - 1, max(0, view[Pane.self]))
            let frame = frames[index]
            view.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    static func frames(in bounds: CGRect, count: Int, sizes: [CGFloat]) -> [CGRect] {
        let n = max(1, count)
        let gap = min(Pair.gap, bounds.width / CGFloat(max(1, n - 1)))
        let available = max(0, bounds.width - gap * CGFloat(n - 1))
        let weights = sizes.count == n && sizes.allSatisfy({ $0.isFinite && $0 > 0 })
            ? sizes : Array(repeating: CGFloat(1), count: n)
        let total = weights.reduce(0, +)
        var x = bounds.minX
        var frames: [CGRect] = []
        for weight in weights {
            let width = available * weight / total
            frames.append(CGRect(x: x, y: bounds.minY, width: width, height: bounds.height))
            x += width + gap
        }
        return frames
    }
}

/// The window's root. SwiftUI sets a window's least and greatest size from
/// what its content measures at a zero and an infinite offer, and when
/// those change it reshapes the window then and there, inside the layout
/// pass, through a full-screen window's tile too (crash #96). Here the
/// content's least size is measured and said (`measured`, for
/// Browser.applyWindowFloor), and SwiftUI is answered the same at those
/// offers whatever the content holds, so it never touches the window again.
struct WindowFloorLayout: Layout {
    let measured: (CGSize) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return proposal.replacingUnspecifiedDimensions() }
        if proposal.width == 0 || proposal.height == 0 { measured(content.sizeThatFits(.zero)) }
        let ideal = proposal.width == nil || proposal.height == nil ? content.sizeThatFits(.unspecified) : .zero
        return CGSize(width: max(Browser.narrowestWindow, proposal.width ?? ideal.width),
                      height: max(Browser.leastHeight, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // With no host sizing options, SwiftUI need not make a zero-size
        // probe. Still tell Yab the content's floor during actual layout;
        // Browser applies it on its own turn, outside this layout pass.
        if let content = subviews.first { measured(content.sizeThatFits(.zero)) }
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }

    /// A measurement must leave the layout pass even on the main thread:
    /// writing Observable Browser state here invalidates the graph SwiftUI
    /// is evaluating (crashes #651/#849). The queue also handles background
    /// layout without consulting Swift's current-executor bookkeeping.
    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { AppKitMainThread.sync { work() } }
    }

    /// The browser's size, including its least size, belongs to AppKit and
    /// Browser.applyWindowFloor. Even intrinsic sizing is unnecessary here.
    @MainActor
    static func host<Content: View>(_ root: Content) -> NSHostingView<Content> {
        let host = WindowHosting.host(root)
        host.safeAreaRegions = []
        return host
    }
}

extension View {
    /// The window's root, its least size given by Yab (WindowFloorLayout).
    func windowFloor(_ browser: Browser) -> some View {
        WindowFloorLayout(measured: { [weak browser] size in
            WindowFloorLayout.onMain { browser?.noteContentFloor(size) }
        }) { self }
        // Keep the root's proposal stable too, including the first window
        // hosted by SwiftUI. The fullscreen title bar overlays our content.
        .ignoresSafeArea()
    }
}

/// The halves' room, the only thing that watches the divider while it is in
/// the hand. What stands in it is built by the window and handed in whole.
/// A parked pane lives above the page, not over it. Its picture is captured
/// once when it is put down; the tab itself remains in the pair in the column.
struct MinimizedSplitShelf: View {
    static let cardHeight: CGFloat = 30
    static let margin: CGFloat = Backdrop.inset
    static let height: CGFloat = cardHeight + 2 * margin
    static let previewWidth: CGFloat = 80
    static let spacing: CGFloat = margin
    let browser: Browser
    @ObservedObject var tab: Tab
    @State private var hovering = false

    var body: some View {
        Button {
                browser.restorePane(tab.id)
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(tab.hasNativePage ? Color.clear : Palette.ink.opacity(hovering ? 0.12 : 0.06))
                    if let image = browser.splitShots[tab.id] {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: Self.previewWidth, height: Self.cardHeight, alignment: .top)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    } else if let note = tab.note {
                        Text(note.text.isEmpty ? "Jot something down..." : note.text)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink.opacity(0.65))
                            .frame(width: 288, height: 80, alignment: .topLeading)
                            .scaleEffect(0.25, anchor: .topLeading)
                            .frame(width: 72, height: 20, alignment: .topLeading)
                            .clipped()
                            .padding(.leading, 20)
                            .padding(.top, 4)
                    }
                    Group {
                        if tab.note != nil {
                            Symbol("note.text", size: 11)
                        } else {
                            Mark(icon: tab.displayIcon, letter: tab.monogram, size: 14)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .background(Palette.ground, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                    .offset(x: -4, y: -4)
                }
                .frame(width: Self.previewWidth, height: Self.cardHeight)
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(Palette.ink.opacity(hovering ? 0.3 : 0.15), lineWidth: 1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay { SplitShelfHandle(tab: tab, browser: browser) }
            .opacity(browser.pendingPane == tab.id || browser.flyingPane == tab.id || browser.splitPreview.draggedPane == tab.id ? 0 : 1)
            .animation(nil, value: browser.flyingPane == tab.id || browser.splitPreview.draggedPane == tab.id)
            .allowsHitTesting(browser.flyingPane != tab.id && browser.splitPreview.draggedPane != tab.id)
            .onHover { hovering = $0 }
            .task(id: hovering) {
                guard hovering, browser.pair(of: tab.id)?.resting.contains(tab.id) == true,
                      SplitDeck.shared.tab?.id != tab.id else { return }
                if tab.hasNativePage {
                    let size = browser.splitShots[tab.id]?.size ?? CGSize(width: 480, height: 720)
                    browser.splitShots[tab.id] = SplitPaneFlight.placeholder(tab, size: size)
                    return
                }
                while !Task.isCancelled, browser.pair(of: tab.id)?.resting.contains(tab.id) == true,
                      SplitDeck.shared.tab?.id != tab.id {
                    await withCheckedContinuation { continuation in
                        tab.glance(width: Self.previewWidth * 2) { image in
                            if let image,
                               browser.pair(of: tab.id)?.resting.contains(tab.id) == true,
                               browser.pendingPane != tab.id, browser.flyingPane != tab.id {
                                browser.splitShots[tab.id] = image
                            }
                            continuation.resume()
                        }
                    }
                    do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                }
            }
            .keyTip("Restore \(tab.label)")
            .accessibilityLabel("Restore \(tab.label)")
            .globalFrame(true) { [book = browser.splitBook, id = tab.id] frame in
                book.paneFlight.card(id, at: frame)
            }
    }
}

struct SplitRoom<Content: View>: View {
    @ObservedObject var drag: SplitDrag
    @ObservedObject var preview: SplitPreview
    let share: CGFloat
    var panes: [Tab.ID] = []
    var sizes: [CGFloat] = []
    let book: SplitBook
    /// The room changed width: the window's least width follows.
    let measured: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        // Keep the same layout container as panes are parked or restored.
        // Switching layout types recreates the native page hosts.
        SplitLayout(share: preview.layoutShare(share, dragging: drag.share),
                    room: preview.room, panes: panes, sizes: drag.many ?? sizes) { content }
            .animation(.interactiveSpring(response: 0.20, dampingFraction: 0.88), value: panes)
            .animation(.interactiveSpring(response: 0.20, dampingFraction: 0.88), value: sizes)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [book] in
                let wider = book.room != $0.width
                book.room = $0.width
                book.place = $0
                if wider { measured() }
            }
    }
}

/// The divider: nothing drawn at rest but the room between the two cards;
/// under the pointer the resize cursor and a short grip. Drag to move it,
/// double-click to make the halves even again.
struct SplitDivider: View {
    @ObservedObject var browser: Browser
    @ObservedObject var drag: SplitDrag
    /// The window's ground shows between two pages laid edge to edge.
    let flat: Bool

    @State private var hovering = false
    @State private var held = false
    @Environment(\.tone) private var tone

    var body: some View {
        ZStack {
            if flat {
                Palette.ground
                Rectangle().fill(Palette.ink.opacity(0.06)).frame(width: 1)
            }
            Capsule()
                .fill(Palette.ink.opacity(held ? 0.5 : 0.28))
                .frame(width: 3, height: 28)
                .opacity((hovering || held) && !drag.ruled ? 1 : 0)
                .animation(Motion.quick, value: hovering || held)
            EdgeHandle(
                changed: { travel in
                    if !held {
                        held = true
                        browser.splitDrag.grabbed = browser.stagePair?.share ?? 0.5
                        browser.beginSplitDrag()
                    }
                    let room = max(1, browser.splitBook.room - Pair.gap)
                    browser.dragSplit(to: (browser.splitDrag.grabbed ?? 0.5) + travel / room)
                },
                ended: { _, _ in
                    held = false
                    browser.endSplitDrag()
                },
                doubled: { browser.equalizeSplit() },
                hover: { hovering = $0 }
            )
        }
        .frame(width: Pair.gap)
        .frame(maxHeight: .infinity)
    }
}

/// Each gap in a larger split adjusts the two panes on either side of it.
struct ManySplitDivider: View {
    @ObservedObject var browser: Browser
    let index: Int
    let flat: Bool
    @State private var hovering = false
    @State private var start: [CGFloat]?
    @State private var panes: [Tab.ID] = []

    var body: some View {
        ZStack {
            if flat {
                Palette.ground
                Rectangle().fill(Palette.ink.opacity(0.06)).frame(width: 1)
            }
            Capsule()
                .fill(Palette.ink.opacity(start == nil ? 0.28 : 0.5))
                .frame(width: 3, height: 28)
                .opacity(hovering || start != nil ? 1 : 0)
            EdgeHandle(
                changed: { travel in
                    if start == nil, let pair = browser.stagePair, pair.visible.count > index + 1 {
                        panes = pair.visible
                        start = pair.visibleSizes
                        browser.splitHeld = true
                    }
                    guard let start, start.count > index + 1, browser.stagePair?.visible == panes else { return }
                    let room = max(1, browser.splitBook.room - Pair.gap * CGFloat(start.count - 1))
                    let least = min(160 / room, (start[index] + start[index + 1]) * 0.49)
                    let left = min(start[index] + start[index + 1] - least,
                                   max(least, start[index] + travel / room))
                    var sizes = start
                    sizes[index + 1] += start[index] - left
                    sizes[index] = left
                    if browser.splitDrag.many != sizes { browser.splitDrag.many = sizes }
                },
                ended: { _, _ in
                    guard start != nil else { return }
                    browser.finishManySplit(browser.splitDrag.many, panes: panes)
                    start = nil
                },
                doubled: {
                    guard let pair = browser.stagePair, pair.visible.count > index + 1 else { return }
                    var sizes = pair.visibleSizes
                    let half = (sizes[index] + sizes[index + 1]) / 2
                    sizes[index] = half
                    sizes[index + 1] = half
                    browser.finishManySplit(sizes, panes: pair.visible)
                },
                hover: { hovering = $0 }
            )
        }
        .frame(width: Pair.gap)
        .frame(maxHeight: .infinity)
        .onDisappear {
            if start != nil {
                browser.finishManySplit(nil, panes: panes)
                start = nil
            }
        }
    }
}

/// The ground the two tabs of a pair share, in the row or down the column:
/// one tab's, drawn across both halves and the gap between them, with a
/// hairline where one ends and the other starts. At rest it is a pin's faint
/// ground, so the two read as one thing; on screen it is the live tab's
/// gray, across both, and how far in you are reads on the half in front.
struct JointGround: View {
    let joint: Joint
    /// The pair is on screen.
    let lit: Bool
    let hovering: Bool
    /// How far down the page in front is, on the half in front; 0 on the
    /// other.
    let reading: CGFloat
    let gap: CGFloat
    /// Side by side, in the row; one over the other, down the column.
    let across: Bool
    /// One of a pair on screen: a chip lifted off the gray, both halves
    /// alike, as in the column's row (PairRow).
    var front = false
    /// For the frost under it lit (SelectionPlate).
    let prefs: Preferences

    @Environment(\.tone) private var tone
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let first = joint == .first
        let round = SideBar.radius
        let shape = across
            ? UnevenRoundedRectangle(
                topLeadingRadius: first ? round : 0, bottomLeadingRadius: first ? round : 0,
                bottomTrailingRadius: first ? 0 : round, topTrailingRadius: first ? 0 : round,
                style: .continuous)
            : UnevenRoundedRectangle(
                topLeadingRadius: first ? round : 0, bottomLeadingRadius: first ? 0 : round,
                bottomTrailingRadius: first ? 0 : round, topTrailingRadius: first ? round : 0,
                style: .continuous)
        ZStack(alignment: .leading) {
            // The selection the open tab wears, in this half's outline:
            // square where the halves meet, rounded at the pair's ends.
            SelectionPlate(corner: round, corners: across ? (first ? .leading : .trailing) : (first ? .top : .bottom),
                           state: lit ? .selected : .resting(hovering: hovering), prefs: prefs, strip: across)
            if front {
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.1) : Palette.ground)
                    .overlay(RoundedRectangle(cornerRadius: Radius.small, style: .continuous).strokeBorder(Palette.ink.opacity(0.07), lineWidth: 0.5))
                    .overlay {
                        if reading > 0 {
                            ReadingFill(progress: reading, outline: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                                .fill(Palette.ink.opacity(0.055))
                                .animation(.easeOut(duration: 0.15), value: reading)
                        }
                    }
                    .padding(3) // design: the chip the column's row has, 22 pt in a 28-pt tab
            } else if reading > 0 {
                ReadingFill(progress: reading, outline: shape)
                    .fill(Palette.ink.opacity(0.055))
                    .animation(.easeOut(duration: 0.15), value: reading)
            }
        }
        // Half the gap each, so the two meet in the middle of it.
        .padding(across ? (first ? .trailing : .leading) : (first ? .bottom : .top), -gap / 2)
        // The hairline in the middle of the gap, drawn by the second, which
        // lies over the first: drawn by the first, the second's ground
        // covered half of it. The padding above draws past the tab without
        // making its frame any larger, so this overlay starts where the tab
        // does, and the line is carried back by half the gap and half its
        // own width.
        .overlay(alignment: across ? .leading : .top) {
            if !first {
                if across {
                    Rectangle().fill(Palette.ink.opacity(0.1)).frame(width: 1, height: 14).offset(x: -(0.5 + gap / 2))
                } else {
                    // The hairline starts where the titles do, past the mark.
                    Rectangle().fill(Palette.ink.opacity(0.1)).frame(height: 1).padding(.leading, 33).padding(.trailing, 10).offset(y: -(0.5 + gap / 2)) // design: from where the titles start, past the mark, to the slot at the end
                }
            }
        }
    }
}

/// How far down a page is, filled in from the left of the outline it reads
/// in: one path, the outline cut where the reading stands, so no mask, and
/// the tab's corners kept at both ends.
struct ReadingFill<Outline: Shape>: Shape {
    var progress: CGFloat
    let outline: Outline

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let cut = CGRect(x: rect.minX, y: rect.minY, width: rect.width * min(1, max(0, progress)), height: rect.height)
        return outline.path(in: rect).intersection(Path(cut))
    }
}

/// Over a half: a faint outline in the accent while its chip is under the
/// pointer. At once, no curve: a state, not a move. The half whose cross is
/// under the pointer is left as it is: the page grayed over read as gone
/// before anything was pressed.
struct HalfHint: View {
    @ObservedObject var hint: SplitHint
    let id: Tab.ID
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous) // design: the half's own corner
        ZStack {
            if hint.hinted == id {
                shape.strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// On a chip, the outline of the one whose half's cross is under the
/// pointer: it goes back to the list.
struct LeaveMark: View {
    @ObservedObject var hint: SplitHint
    let id: Tab.ID

    var body: some View {
        if hint.leaving == id {
            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}

extension Browser {
    /// The tab whose color the window and its chrome wear: the one in
    /// front, or none while two share the screen, so the window keeps its
    /// own look rather than turning with every click from half to half.
    var dresser: Tab? { stagePair == nil ? active : nil }
}
