import AppKit
import SwiftUI
import WebKit
import OSLog

// A tab carried out of the column or the row over the pages, to be put
// beside the page there, or in place of one half of a pair, or, one of the
// pair itself, in the other half's place.
//
// One object the whole way (papers/family-values-motion, P3 and P4): the
// row under the hand is lifted as itself, and over the pages it becomes a
// card of its own page, which is what lands as the half. The page it is
// carried over makes room for it rather than a tint coming over it: held,
// cut to the half it will keep and carried there. Where it would land is
// outlined at once, and that outline is the one the half in front wears
// once it has landed. A half the tab takes the place of is dimmed while the
// hand is over it and, let go, flies back into its own row, where it now
// lives, a tab again; let go over nothing, the card goes back into its row
// the way it came. Only geometry moves, never for more than 0.3 s, exits
// quicker than entrances.
//
// And none of it is SwiftUI's. The hand moves the mouse a hundred times a
// second: each move sets one layer's position in a transaction without
// actions and tests the pointer against rectangles taken when the tab came
// out. Everything else is started when the part of the pages under the hand
// changes, a few times a drag, and runs in the render server: the card's
// shape, the zone, the page's mask and carry (StageView.preview), the
// paper's outline (PaperView.preview). Room made beside a lone page is
// the one exception: the window is laid out there at once, the page in
// front in the half it keeps with the band it will have, drawn there by
// Core Animation and given its width on the way (Browser.previewSplit),
// so the page reads at its new width before the tab is let go, and
// letting go only puts the tab in the room already shown. The card's picture is the one
// TabGlance keeps of a tab left behind, cut off the main thread; the
// picture of a half going back to its row is taken as the hand reaches it,
// WebKit painting it in the page's process.

@MainActor
final class SplitDeck {
    static let shared = SplitDeck()

    /// What letting go over a part of the pages does.
    enum Drop: Equatable {
        /// Beside the page on screen, on this side of it.
        case beside(Side)
        /// In place of this half of the pair on screen.
        case instead(Tab.ID)
        /// The two halves change places: the tab is one of them.
        case swap
        /// Park a visible split pane in the top shelf.
        case park(Int)
        /// Restore a parked pane at this visible slot.
        case insert(Int)
        /// Put this pane back in the sidebar as a separate tab.
        case detach
        /// Over the middle of a lone page: the tab opens in its place.
        case open
        /// Over the chat's column: the tab is given to the chat.
        case chat

        var parkingSlot: Int? {
            if case .park(let slot) = self { return slot }
            return nil
        }

        var isParking: Bool { parkingSlot != nil }

        var isLiveReflow: Bool {
            switch self {
            case .park(_), .insert(_): return true
            default: return false
            }
        }
    }

    /// One part of the pages the tab can be let go over: where the hand has
    /// to be, the card it would make there, and where the page on screen
    /// goes to make that room.
    private struct Target {
        let over: CGRect
        let card: CGRect
        let drop: Drop
        /// Beside a lone page: the half that page keeps.
        var keeps: CGRect?
    }

    /// The curves (Motion's, for Core Animation): room made and a card
    /// shaped on the arrive curve; given back quicker; a landing, a flight
    /// and a change of places on the reshape curve.
    @MainActor private enum Beat {
        static let arrive = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        static var lift: CFTimeInterval { 0.22 * slow }
        /// The page's own curves for the room (Reshape.Pace.room, unroom),
        /// so the empty half opens as the page's edge leaves it.
        static var room: CFTimeInterval { Reshape.Pace.room.duration * slow }
        static var back: CFTimeInterval { Reshape.Pace.unroom.duration * slow }
        static var home: CFTimeInterval { 0.18 * slow }
        static var land: CFTimeInterval { 0.30 * slow }
        static var fly: CFTimeInterval { 0.30 * slow }
        static var dim: CFTimeInterval { 0.12 * slow }
        static let shelf = CAMediaTimingFunction(controlPoints: 0.24, 0.82, 0.28, 1.10)
        /// A state shown, not moved: the outline and the dimming (P6).
        static var state: CFTimeInterval { 0.04 * slow }
    }

    /// Every beat drawn this many times slower, for looking at the frames
    /// in a test world (`bench split act=slow`).
    static var slow: CFTimeInterval = 1

    /// The card over the pages: its size, the band its title sits in, and
    /// where the hand holds it.
    private enum Card {
        static let size = CGSize(width: 160, height: 106)
        static let band: CGFloat = 26
        static let grip = CGPoint(x: 26, y: 13)
    }

    private(set) var tab: Tab?
    private weak var browser: Browser?
    private var sky: Sky?
    private let cursorOwner = UUID()

    private func releaseCursor() {
        TabDragCursor.end(cursorOwner)
    }
    private var targets: [Target] = []
    private var aim: Int?
    /// Where the tab stood in its list, in the window from its top left.
    private var home: CGRect = .zero
    /// A visible split pane carried from the sidebar: its whole frame is
    /// shown in the hand while its place is left clear underneath.
    private var sourceFrame: CGRect?
    private var latestPreview: NSImage?
    /// The pane's real SwiftUI surface, captured before the drag hides the
    /// source. Notes use this as their background and paint WebKit's snapshot
    /// into the editor's frame over it.
    private var nativeBasePreview: NSImage?
    /// The row's title type, as the row wrote it.
    private var titleFont = NSFont.systemFont(ofSize: 12.5)
    private var titleLine: CGFloat { ceil(titleFont.ascender - titleFont.descender) }
    /// Where the pill is held, from the pointer.
    private var grip: CGPoint = .zero
    private var overPages = false
    /// The room and the tab in front when the tab came out: either
    /// changing under the hand, a room made is taken back, safely.
    private var place: CGRect = .zero
    private var front: Tab.ID?
    private var keys: Any?
    /// Counts decks taken out, so a late check on one is not taken for the next.
    private var turns = 0
    /// The drag source can be removed by the live preview. Once that has
    /// happened, the window monitor takes over for the rest of this drag.
    private var windowTracking = false
    /// Esc pressed: nothing more until the hand lets go.
    private var cancelled = false
    /// The pages on screen, found once when the tab comes out.
    private var stages: [Tab.ID: StageView] = [:]
    private var papers: [PaperView] = []
    /// Pictures of the halves on screen, taken as the hand reaches them or
    /// the pointer the cross on one.
    private var shots: [Tab.ID: CGImage] = [:]
    /// Where the halves' pages are drawn, from the window's top left, as the
    /// hand reached the other half.
    private var pageFrames: [Tab.ID: CGRect] = [:]
    /// The carried card follows the page while the pointer is down. Stop its
    /// snapshots as soon as the hand lets go or returns to the row.
    private var livePreviewTask: Task<Void, Never>?
    private var livePreviewTurn = 0

    /// Whether a change of places can be drawn by the deck: both pictures
    /// in hand. The browser then lays the halves out at once (swapHalves).
    var canCarrySwap: Bool {
        guard let pair = browser?.stagePair else { return false }
        return [pair.first, pair.second].allSatisfy { shots[$0] != nil && pageFrames[$0] != nil }
    }

    // The layers: the hand, at the pointer; the card hanging from it; in the
    // card, a clip with the title band and the picture; the zone; a veil
    // over the tab's own half.
    private let hand = CALayer()
    private let card = CALayer()
    private let sourcePlaceholder = CALayer()
    private let clip = CALayer()
    private let band = CALayer()
    private let mark = CALayer()
    private let dragGrip = CAShapeLayer()
    private let shelfMark = CALayer()
    private let title = CATextLayer()
    private let mini = CALayer()
    private let sheet = CALayer()
    private let zone = CALayer()
    private let tint = CALayer()
    private let badge = CALayer()
    private let veil = CALayer()

    var active: Bool { tab != nil }

    /// The hand is over a side of the pages where letting go makes or
    /// changes a pair: a screen's edge there is Split View's, not the
    /// tear-off's (TearOff.hear, #245a).
    var pairing: Bool {
        guard active, let aim else { return false }
        switch targets[aim].drop {
        case .beside, .instead, .swap, .park(_), .insert(_), .detach: return true
        case .open, .chat: return false
        }
    }

    // MARK: - taking it out

    /// The tab has left its list over the pages. False, and nothing shown,
    /// when there is nowhere it could go.
    @discardableResult
    /// `home`: what the hand took it by, when that is not its row, a
    /// half's band: the card lifts from there and goes back there.
    func begin(_ tab: Tab, in browser: Browser, at: CGPoint? = nil, home given: CGRect? = nil) -> Bool {
        let started = Meter.start()
        defer { Meter.note(.begin, since: started) }
        guard self.tab == nil, landing == nil, let window = Links.window, let content = window.contentView else { return false }
        // The chat's column first: the tab in front, which has nowhere to
        // go among the pages, can still be given to the chat.
        let targets = (Self.chat(for: tab, in: browser, content: content).map { [$0] } ?? []) + Self.targets(for: tab, in: browser)
        guard !targets.isEmpty else { return false }
        turns += 1
        self.tab = tab
        self.browser = browser
        if browser.pair(of: tab.id)?.visible.contains(tab.id) == true,
           let frame = browser.splitBook.frames[tab.id], frame.width > 0, frame.height > 0 {
            sourceFrame = frame
        } else {
            sourceFrame = nil
        }
        if let frame = sourceFrame, let note = tab.note {
            // The Note's ground is a veil over the workspace. Recreate that
            // veil on transparency instead of baking the source workspace
            // into the card image.
            nativeBasePreview = SplitPaneFlight.surface(size: frame.size, dark: note.editor?.dark ?? true)
        } else if let frame = sourceFrame, tab.routineSheet != nil {
            nativeBasePreview = SplitPaneFlight.placeholder(tab, size: frame.size)
        } else {
            nativeBasePreview = nil
        }
        self.targets = targets
        aim = nil
        cancelled = false
        windowTracking = false
        overPages = false
        place = browser.splitBook.place
        front = browser.activeID
        // No band is built ahead: a page with none is carried by Core
        // Animation alone (`slide`), one with one has it already.
        wanted = nil
        speed = 0
        lastMove = nil
        find(in: content)
        sky = Sky.over(content)
        sky?.take()
        guard let sky else { return false }
        TabDragCursor.begin(cursorOwner)
        let point = at ?? sky.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        // The row as it stood, and the hand on it where it is now: out past
        // its end, it is held by its end.
        titleFont = .systemFont(ofSize: SidebarTypography.current)
        home = given ?? browser.keySky.place(tab.id) ?? CGRect(x: point.x - 90, y: point.y - 14, width: 180, height: 28)
        grip = CGPoint(x: min(max(8, point.x - home.minX), home.width - 8), y: min(max(4, point.y - home.minY), home.height - 4))
        dress(tab, in: sky)
        followLivePreview(tab)
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, self.active else { return event }
            if event.type == .leftMouseDragged {
                if self.windowTracking { MainActor.assumeIsolated { self.move(event: event) } }
                return event
            }
            if event.type == .leftMouseUp {
                // Finish at the window level because previewing a parked
                // pane can hide the shelf handle that started this drag.
                if self.windowTracking { MainActor.assumeIsolated { self.move(event: event) } }
                let turn = self.turns
                let inWindow = event.window === self.sky?.window
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.turns == turn, self.active else { return }
                        guard inWindow, let tab = self.tab, let browser = self.browser else {
                            self.leave()
                            return
                        }
                        if let drop = self.end() { browser.dropSplit(tab, drop) }
                    }
                }
                return event
            }
            guard let sky = self.sky, event.window === sky.window, event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
            MainActor.assumeIsolated { self.cancel() }
            return nil
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        move(to: point)
        return true
    }

    /// The hand moved: the card follows it; the card's shape, the zone and
    /// the room made change only when what is under the hand does.
    func move(to given: CGPoint? = nil) {
        let started = Meter.start()
        defer { Meter.note(.move, since: started) }
        guard active, !cancelled, let sky, let window = sky.window else { return }
        // The event being handled, the move that brought the drag here;
        // between events, where the pointer is. `given`, in the window's
        // space from its top left, for the bench.
        let event = NSApp.currentEvent
        let inWindow = event.flatMap { [.leftMouseDragged, .leftMouseDown, .leftMouseUp].contains($0.type) && $0.window === window ? $0.locationInWindow : nil }
            ?? window.mouseLocationOutsideOfEventStream
        let point = given ?? sky.convert(inWindow, from: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hand.position = point
        CATransaction.commit()
        pace(at: point)
        let over = browser.map { $0.flank == .left ? point.x > $0.splitBook.place.minX - 4 : point.x < $0.splitBook.place.maxX + 4 } ?? true
        if over != overPages {
            overPages = over
            shape(over ? (sourceFrame == nil ? .card : .pane) : .pill)
        }
        setSourcePlaceholder(over)
        // The window or the page in front changed under the hand: the room
        // goes back and the tab with it, as for Esc.
        if let browser, browser.splitBook.place != place || browser.activeID != front {
            cancel()
            return
        }
        // A little past a part's edge is still that part: a hand trembling
        // on the line doesn't send the page back and forth.
        var next = targets.firstIndex { $0.over.contains(point) }
        if let aim, next == nil || next != aim, targets[aim].over.insetBy(dx: -Self.hold, dy: -Self.hold).contains(point) { next = aim }
        // A parked card has no source frame. The live slot keeps it hidden
        // through further moves inside the same target, including mouse-up.
        if next.map({ targets[$0].drop.isLiveReflow }) != true {
            browser?.splitPreview.draggedPane = over && sourceFrame != nil ? tab?.id : nil
        }
        guard next != aim else { return intend() }
        let was = aim
        aim = next
        aimed(from: was.map { targets[$0] }, to: next.map { targets[$0] })
    }

    /// Let go: what it was over, if anything. Over something, the card
    /// lands as that half (`land`, once the browser has made it); over
    /// nothing, it goes back into its row.
    func end() -> Drop? {
        // Mouse-up can land between drag events. Re-evaluate its final point
        // so a parked pane does not snap back when released in a split slot.
        if active { move() }
        releaseCursor()
        guard active else { return nil }
        stopLivePreview()
        let drop = cancelled ? nil : aim.map { targets[$0].drop }
        let keepsSplitPreview: Bool
        if let drop {
            switch drop {
            case .park(_), .insert(_): keepsSplitPreview = true
            default: keepsSplitPreview = false
            }
        } else {
            keepsSplitPreview = false
        }
        if !keepsSplitPreview { browser?.splitPreview.clearDrag() }
        if !keepsSplitPreview, let id = tab?.id { browser?.splitShots[id] = nil }
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        browser?.chatTabOver = false
        if let drop, let aim {
            landing = Landing(tab: tab, drop: drop, card: targets[aim].card, from: carriedFrame)
            // Never left waiting on a drop the browser didn't take.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Self.slow) { [weak self] in
                if self?.landing != nil { self?.land() }
            }
        } else if !cancelled {
            goHome()
        }
        tab = nil
        targets = []
        aim = nil
        return drop
    }

    private func move(event: NSEvent) {
        guard let sky, event.window === sky.window else { return }
        move(to: sky.convert(event.locationInWindow, from: nil))
    }

    /// How far past a part's edge the hand still counts as over it.
    private static let hold: CGFloat = 14

    /// Brought back over the list: the deck goes, the drag goes on there,
    /// the page takes its width back.
    func leave() {
        releaseCursor()
        guard active else { return }
        stopLivePreview()
        browser?.splitPreview.clearDrag()
        setSourcePlaceholder(false)
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        giveRoomBack()
        tab = nil
        targets = []
        aim = nil
        browser?.chatTabOver = false
        fadeOut(after: 0)
    }

    /// Esc, for the bench.
    func cancelNow() { cancel() }

    private func cancel() {
        releaseCursor()
        guard active, !cancelled else { return }
        browser?.splitPreview.clearDrag()
        cancelled = true
        aim = nil
        browser?.chatTabOver = false
        goHome()
    }

    // MARK: - where it can go

    private static func targets(for tab: Tab, in browser: Browser) -> [Target] {
        var sidebar: [Target] = []
        if browser.pair(of: tab.id) != nil, !browser.prefs.sideShut,
           let content = (BrowserWindows.shared.window(for: browser) ?? Links.window)?.contentView {
            let room = browser.splitBook.place
            let bounds = content.bounds
            let left = browser.flank == .left
            let x = left ? bounds.minX : room.maxX
            let width = left ? room.minX - bounds.minX : bounds.maxX - room.maxX
            if width > 0, room.height > 0 {
                let area = CGRect(x: x, y: room.minY, width: width, height: room.height)
                sidebar = [Target(over: area, card: area, drop: .detach)]
            }
        }
        if let pair = browser.pair(of: tab.id), pair.resting.contains(tab.id) {
            return sidebar + parkingTargets(in: browser, moving: tab.id) + insertTargets(in: browser, pair: pair, moving: tab.id)
        }
        // A separate tab joins the current split rather than replacing a pane.
        if let pair = browser.stagePair, let page = browser.active,
           !pair.contains(tab.id), browser.canCarry(tab, beside: page) {
            return parkingTargets(in: browser, moving: tab.id) + insertTargets(in: browser, pair: pair, moving: tab.id)
        }
        if let pair = browser.stagePair, pair.visible.contains(tab.id) {
            return sidebar + parkingTargets(in: browser, moving: tab.id) + insertTargets(in: browser, pair: pair, moving: tab.id)
        }
        let shelf = parkingTargets(in: browser, moving: tab.id)
        return sidebar + shelf + pageTargets(for: tab, in: browser)
    }

    private static func parkingTargets(in browser: Browser, moving: Tab.ID) -> [Target] {
        guard browser.splitAddAtTop else { return [] }
        let flight = browser.splitBook.paneFlight
        let zones = flight.parkingInsertionZones(excluding: moving)
        guard !zones.isEmpty else { return [] }
        guard browser.pair(of: moving)?.resting.contains(moving) == true else {
            return [Target(over: flight.parkingZone, card: zones[0], drop: .park(0))]
        }
        return zones.enumerated().map { slot, zone in
            Target(over: zone, card: zone, drop: .park(slot))
        }
    }

    private static func insertTargets(in browser: Browser, pair: Pair, moving: Tab.ID? = nil) -> [Target] {
        let room = browser.splitBook.place
        let count = pair.visible.filter { $0 != moving }.count + 1
        guard room.width > 0, room.height > 0, count >= 2 else { return [] }
        let zone = room.width / CGFloat(count)
        return (0..<count).map { slot in
            let over = CGRect(x: room.minX + CGFloat(slot) * zone, y: room.minY, width: zone, height: room.height)
            let card: CGRect
            if count == 2 {
                card = SplitLayout(share: pair.share).frame(for: slot == 0 ? .left : .right, in: room)
            } else {
                let width = max(0, (room.width - CGFloat(count - 1) * Pair.gap) / CGFloat(count))
                card = CGRect(x: room.minX + CGFloat(slot) * (width + Pair.gap), y: room.minY, width: width, height: room.height)
            }
            return Target(over: over, card: card, drop: .insert(slot))
        }
    }

    private static func pageTargets(for tab: Tab, in browser: Browser) -> [Target] {
        if let pair = browser.stagePair, pair.members.count > 2 {
            let panes = pair.visible.compactMap { id -> (Tab.ID, CGRect)? in
                guard let frame = browser.splitBook.frames[id], frame.width > 0 else { return nil }
                return (id, frame)
            }
            return panes.filter { $0.0 != tab.id }.map {
                Target(over: $0.1, card: $0.1, drop: .instead($0.0))
            }
        }
        if let pair = browser.stagePair, let (left, right) = browser.halves() {
            let halves = [(pair.first, left), (pair.second, right)]
            if pair.contains(tab.id) {
                // One of the two: over the other, they change places.
                return halves.filter { $0.0 != tab.id }.map { Target(over: $0.1, card: $0.1, drop: .swap) }
            }
            // A pin stays in the grid: a copy of its page takes the half
            // (Browser.dropSplit).
            guard browser.canPlace(tab) || browser.canHost(tab) else { return [] }
            return halves.map { Target(over: $0.1, card: $0.1, drop: .instead($0.0)) }
        }
        let page = browser.splitBook.place
        guard let active = browser.active, active.id != tab.id, page.width > 0 else { return [] }
        // No room to be had, a pin, a task's folder: the whole page opens
        // the tab, as a click on its row would.
        guard browser.canCarry(tab, beside: active) else { return [Target(over: page, card: page, drop: .open)] }
        // A third of the page from either edge; the middle is nowhere, so
        // there is a place to let go that does nothing. The halves as
        // SplitLayout will lay them out.
        let third = page.width / 3
        let first = ((page.width - Pair.gap) * 0.5).rounded()
        let left = CGRect(x: page.minX, y: page.minY, width: first, height: page.height)
        let right = CGRect(x: page.minX + first + Pair.gap, y: page.minY, width: page.width - first - Pair.gap, height: page.height)
        return [
            Target(over: CGRect(x: page.minX, y: page.minY, width: third, height: page.height),
                   card: left, drop: .beside(.left), keeps: right),
            Target(over: CGRect(x: page.maxX - third, y: page.minY, width: third, height: page.height),
                   card: right, drop: .beside(.right), keeps: left),
            // The middle: let go there, the tab opens over the page, nothing
            // made room for.
            Target(over: CGRect(x: page.minX + third, y: page.minY, width: page.width - 2 * third, height: page.height),
                   card: page, drop: .open),
        ]
    }

    /// The chat's column, out and still, as a place to let a tab go: it
    /// becomes one of the things the next message carries. Not a private
    /// tab, which gives the chat nothing of its own (ChatComposer.page).
    private static func chat(for tab: Tab, in browser: Browser, content: NSView) -> Target? {
        guard browser.chatOpen, !browser.chatMoving, !tab.shy else { return nil }
        var queue = [content]
        while let view = queue.popLast() {
            if let column = view as? ChatColumnView, column.window != nil {
                let rect = flipped(column.convert(column.bounds, to: nil), in: content)
                return rect.width > 0 ? Target(over: rect, card: rect, drop: .chat) : nil
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// The pages on screen and their paper, looked for once.
    private func find(in content: NSView) {
        stages = [:]
        papers = []
        var queue = [content]
        while let view = queue.popLast() {
            if let stage = view as? StageView, let id = stage.shows { stages[id] = stage }
            if let paper = view as? PaperView { papers.append(paper) }
            queue.append(contentsOf: view.subviews)
        }
    }

    private func paper(around rect: CGRect) -> PaperView? {
        papers.first { paper in
            guard paper.window != nil else { return false }
            let frame = paper.convert(paper.bounds, to: nil)
            return frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: rect.midX, y: frame.midY))
                && abs(frame.width - rect.width - 2) < 3
        }
    }

    // MARK: - over the pages

    /// What is under the hand changed.
    private func aimed(from old: Target?, to new: Target?) {
        let started = Meter.start()
        defer { Meter.note(.aim, since: started) }
        guard let browser, let tab else { return }
        previewLiveLayout(for: new)
        // Parking inserts at the left edge. No placeholder slot is needed.
        if new?.drop.isParking == true {
            shape(.shelf)
        } else if old?.drop.isParking == true {
            shape(overPages ? (sourceFrame == nil ? .card : .pane) : .pill)
        }
        if let new, case .insert(_) = new.drop, isParkedPane {
            shape(.pane)
        }
        // Room made beside the page closes with its own zone (closeRoom).
        let roomShut = roomed != nil
        // Whatever the last place asked of the pages, taken back first; the
        // next one asks again from wherever that has got to.
        if case .instead(let id) = old?.drop, new?.drop != old?.drop { dim(nil, of: id) }
        if case .swap = old?.drop, new?.drop != .swap { ownVeil(false) }
        if old?.drop == .chat, new?.drop != .chat { browser.chatTabOver = false }
        // Room taken back only when no other side asks for it: from one
        // side to the other, the page goes straight there.
        if old?.keeps != nil, new?.keeps == nil { giveRoomBack() }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.state)
        card.borderWidth = new == nil || new?.drop.isLiveReflow == true ? 0 : 1.5
        CATransaction.commit()
        guard let new else {
            // An empty half closes with the room (giveRoomBack).
            if old?.keeps == nil { showZone(nil) }
            return
        }
        // Felt in the trackpad: a half to take over or trade, at once; room
        // beside the page once it opens (`makeRoom`), not as the hand
        // crosses a side on its way to the other.
        if new.keeps == nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        switch new.drop {
        case .detach:
            showZone(nil)
        case .park(_), .insert(_):
            showZone(nil)
        case .beside(let side):
            // The page on screen goes to the half it keeps, laid out there:
            // at once from the other side's room, otherwise once the hand
            // means it (`intend`).
            wanted = (side, new.card, new.keeps ?? new.card)
            if roomed != nil { makeRoom() } else { intend() }
        case .open:
            // The page outlined, as Arc does: this is where it opens.
            outlinePage(new.card)
        case .chat:
            // The column's own drop zone, as for a file dragged there; none
            // of the deck's, which a page passed over may have left up.
            if !roomShut { showZone(nil) }
            browser.chatTabOver = true
        case .instead(let id):
            showZone(new.card, opaque: false)
            dim(new.card, of: id)
            picture(of: id)
        case .swap:
            showZone(new.card, opaque: false)
            ownVeil(true)
            // Both halves' pictures, for the change of places to be drawn
            // by the deck alone.
            if let pair = browser.stagePair {
                for id in [pair.first, pair.second] {
                    picture(of: id)
                    if let stage = stages[id], stage.window != nil { pageFrames[id] = Self.flipped(stage.convert(stage.bounds, to: nil), in: stage.window?.contentView) }
                }
            }
            _ = tab
        }
    }

    /// Reflow the split or parking row beneath the hand. The floating page
    /// fills the reserved slot; the committed pair is untouched until drop.
    private func previewLiveLayout(for target: Target?) {
        guard let browser, let tab else { return }
        guard let target else {
            browser.splitPreview.panes = nil
            browser.splitPreview.sizes = nil
            if isParkedPane {
                // Once the pointer leaves the shelf, the floating card owns
                // the tab. Do not leave a second copy behind in the row.
                browser.splitPreview.parking = browser.minimizedPanes.filter { $0 != tab.id }
                browser.splitPreview.draggedPane = nil
            } else {
                browser.splitPreview.parking = nil
                browser.splitPreview.draggedPane = overPages && sourceFrame != nil ? tab.id : nil
            }
            return
        }
        guard let pair = browser.stagePair ?? browser.pair(of: browser.activeID) else {
            browser.splitPreview.panes = nil
            browser.splitPreview.sizes = nil
            browser.splitPreview.parking = nil
            return
        }
        switch target.drop {
        case .insert(let slot):
            var order = pair.visible.filter { $0 != tab.id }
            order.insert(tab.id, at: min(max(0, slot), order.count))
            browser.splitPreview.panes = order
            browser.splitPreview.sizes = pair.sizes == nil ? nil : pair.relativeSizes(for: order)
            browser.splitPreview.parking = browser.minimizedPanes.filter { $0 != tab.id }
            browser.splitPreview.draggedPane = tab.id
        case .park(let slot):
            if pair.visible.contains(tab.id) {
                let order = pair.visible.filter { $0 != tab.id }
                browser.splitPreview.panes = order
                browser.splitPreview.sizes = pair.sizes == nil ? nil : pair.relativeSizes(for: order)
            } else {
                browser.splitPreview.panes = nil
                browser.splitPreview.sizes = nil
            }
            var resting = browser.minimizedPanes.filter { $0 != tab.id }
            // A pane being parked stays only in the hand until release. A
            // pane already on the shelf still previews its reorder slot.
            if !pair.visible.contains(tab.id) {
                resting.insert(tab.id, at: min(max(0, slot), resting.count))
            }
            browser.splitPreview.parking = resting
            browser.splitPreview.draggedPane = tab.id
        default:
            browser.splitPreview.panes = nil
            browser.splitPreview.sizes = nil
            if isParkedPane {
                browser.splitPreview.parking = browser.minimizedPanes.filter { $0 != tab.id }
                browser.splitPreview.draggedPane = nil
            } else {
                browser.splitPreview.parking = nil
                browser.splitPreview.draggedPane = overPages && sourceFrame != nil ? tab.id : nil
            }
        }
        if browser.splitPreview.draggedPane == tab.id { windowTracking = true }
    }

    // MARK: - meaning it

    /// Room a side asks for, not made yet: the hand may only be passing
    /// over it, as it does over the left third on its way to the right from
    /// the column. Made once the hand slows or stops there; a page laid out
    /// at half its width and back for a side crossed on the way cost three
    /// motions and some twenty-five layouts in WebKit for one drag.
    private var wanted: (side: Side, card: CGRect, keeps: CGRect)?
    /// The hand's speed, in points a second, smoothed over the last moves.
    private var speed: CGFloat = 0
    private var lastMove: (point: CGPoint, at: CFTimeInterval)?
    private var moves = 0
    /// Slower than this, the hand is there to stay.
    private static let steady: CGFloat = 450
    /// Still for this long, it is too.
    private static let still: CFTimeInterval = 0.09

    private func pace(at point: CGPoint) {
        let now = CACurrentMediaTime()
        if let last = lastMove, now > last.at {
            let quick = hypot(point.x - last.point.x, point.y - last.point.y) / CGFloat(now - last.at)
            speed = speed * 0.5 + quick * 0.5
        }
        lastMove = (point, now)
        moves += 1
    }

    /// The room asked for, made if the hand has slowed; otherwise looked
    /// at again once it has been still a moment.
    private func intend() {
        guard wanted != nil else { return }
        if speed < Self.steady { return makeRoom() }
        let move = moves, turn = turns
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.still) { [weak self] in
            guard let self, self.turns == turn, self.moves == move, self.active, !self.cancelled else { return }
            self.makeRoom()
        }
    }

    private func makeRoom() {
        guard let room = wanted, let browser, aim.map({ targets[$0].drop }) == .beside(room.side) else { return }
        wanted = nil
        // A page with no band over it is carried to its half by Core
        // Animation alone, as Arc does: no band to bring, nothing in the
        // window laid out until the tab is let go. A page with one has it
        // moved with it, laid out there (Browser.previewSplit).
        if !browser.barShown, let id = browser.activeID, slide(id, keeping: room.keeps) {
            slid = id
        } else {
            browser.previewSplit(room.side)
        }
        roomed = room.side
        openRoom(room.card, side: room.side)
        // The room opening is felt, firmly, as Arc's is.
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// The page given back its whole width, if room was made, and the
    /// empty half closing as it does.
    private func giveRoomBack() {
        wanted = nil
        guard let side = roomed else { return }
        roomed = nil
        if let id = slid {
            slid = nil
            stages[id]?.preview(nil, duration: Beat.back, timing: Beat.arrive)
            for paper in papers where paper.previewing != nil { paper.preview(nil, duration: Beat.back, timing: Beat.arrive) }
        } else {
            browser?.previewSplit(nil)
        }
        closeRoom(side)
    }

    /// The page carried by Core Animation, held at its width and cut to its
    /// half, and its paper with it; laid out at the half's width once it is
    /// there (StageView.preview). False where the page isn't on screen.
    private func slide(_ id: Tab.ID, keeping rect: CGRect) -> Bool {
        guard let browser, let stage = stages[id], stage.window != nil, let content = Links.window?.contentView else { return false }
        let frame = stage.convert(stage.bounds, to: nil)
        stage.preview(CGRect(x: rect.minX, y: frame.minY, width: rect.width, height: frame.height), duration: Beat.room, timing: Beat.arrive)
        // The room is kept from the window's top left, as SwiftUI has it;
        // the paper's frame runs up from the window's bottom.
        let room = content.convert(browser.splitBook.place, to: nil)
        let whole = CGRect(x: frame.minX, y: room.minY, width: frame.width, height: room.height)
        if let paper = paper(around: whole) {
            paper.preview(CGRect(x: rect.minX, y: whole.minY, width: rect.width, height: whole.height), duration: Beat.room, timing: Beat.arrive)
        }
        return true
    }

    /// The page carried by Core Animation, while it is.
    private var slid: Tab.ID?

    /// The side room was made on, beside the page in front.
    private var roomed: Side?

    /// The empty half, as the page's edge leaves it: an empty page's card,
    /// filled in the ground a blank page has, with the card's corners and a
    /// hairline, as Arc draws it. Nothing in it says what it is for: the
    /// card in the hand does. Opened from the room's outer edge on the
    /// page's own curve, a frame behind the page, so it is never drawn over
    /// the page still on its way.
    private func openRoom(_ rect: CGRect, side: Side) {
        let edge = Self.edge(of: rect, side: side)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zone.removeAllAnimations()
        zone.backgroundColor = blank
        zone.borderColor = quiet
        zone.borderWidth = 1
        tint.isHidden = true
        badge.isHidden = true
        zone.frame = edge
        zone.opacity = 1
        CATransaction.commit()
        // Drawn from the edge explicitly: the edge was set in this same
        // pass, and an implicit animation starts from what was last on
        // screen, the window's top left, the outline sweeping in across
        // the page from there.
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.room)
        CATransaction.setAnimationTimingFunction(Beat.arrive)
        zone.frame = rect
        Self.from(edge, on: zone)
        CATransaction.commit()
        // A frame behind the page, which starts its curve a frame after
        // it is asked to (Browser.previewSplit).
        let later = CACurrentMediaTime() + 1.0 / 60
        for key in ["position", "bounds"] {
            guard let move = zone.animation(forKey: key)?.copy() as? CABasicAnimation else { continue }
            move.beginTime = later
            move.fillMode = .backwards
            zone.add(move, forKey: key)
        }
    }

    /// The empty half closing into its edge as the page takes it back.
    private func closeRoom(_ side: Side) {
        let edge = Self.edge(of: zone.frame, side: side)
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.back)
        CATransaction.setAnimationTimingFunction(Beat.arrive)
        zone.frame = edge
        zone.opacity = 0
        CATransaction.commit()
    }

    /// The page the tab would open in, outlined in the accent: nothing
    /// over it, nothing moved.
    private func outlinePage(_ rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zone.removeAllAnimations()
        zone.frame = rect
        zone.backgroundColor = nil
        zone.borderColor = NSColor.controlAccentColor.cgColor
        zone.borderWidth = 2
        tint.isHidden = true
        badge.isHidden = true
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.state)
        zone.opacity = 1
        CATransaction.commit()
    }

    /// A zone's outer edge, as a line: where the empty half opens from.
    private static func edge(of rect: CGRect, side: Side) -> CGRect {
        CGRect(x: side == .left ? rect.minX : rect.maxX, y: rect.minY, width: 0, height: rect.height)
    }

    /// The zone: outlined in the accent at once, on the ground of an empty
    /// half when room is made for it, over the half when it takes a half's
    /// place. The tab's mark in its middle, faint.
    private func showZone(_ rect: CGRect?, opaque: Bool = false) {
        guard let rect else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(Beat.state * 2)
            zone.opacity = 0
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zone.removeAllAnimations()
        zone.frame = rect
        tint.frame = zone.bounds
        tint.isHidden = false
        badge.isHidden = false
        badge.position = CGPoint(x: zone.bounds.midX, y: zone.bounds.midY)
        zone.backgroundColor = opaque ? ground : nil
        zone.borderColor = NSColor.controlAccentColor.cgColor
        zone.borderWidth = 1.5
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.state)
        zone.opacity = 1
        CATransaction.commit()
    }

    /// A half to be replaced, dimmed while the hand is over it: the ground
    /// laid over it, band and page, so that it reads a step back.
    private func dim(_ rect: CGRect?, of id: Tab.ID) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.dim)
        if let rect {
            CATransaction.setDisableActions(true)
            veil.frame = rect
            CATransaction.setDisableActions(false)
            veil.opacity = 0.65
        } else {
            veil.opacity = 0
        }
        CATransaction.commit()
    }

    /// The tab's own half, one of the pair, dimmed while it is in the hand
    /// over the other.
    private func ownVeil(_ on: Bool) {
        guard let browser, let tab, let (left, right) = browser.halves(), let pair = browser.stagePair else { return }
        dim(on ? (pair.first == tab.id ? left : right) : nil, of: tab.id)
    }

    // MARK: - the card

    private enum Form { case pill, card, pane, shelf }
    private var form: Form?

    private var paneFrame: CGRect? {
        if let sourceFrame { return sourceFrame }
        guard let aim, targets.indices.contains(aim), case .insert(_) = targets[aim].drop else { return nil }
        return targets[aim].card
    }

    private var isParkedPane: Bool {
        guard let tab else { return false }
        return browser?.pair(of: tab.id)?.resting.contains(tab.id) == true
    }

    private var paneCardSize: CGSize {
        guard let paneFrame, paneFrame.width > 0, paneFrame.height > 0 else { return Card.size }
        let scale = min(0.64, min(560 / paneFrame.width, 420 / paneFrame.height))
        return CGSize(width: paneFrame.width * scale, height: paneFrame.height * scale)
    }

    private func previewPicture(_ image: NSImage, for form: Form) -> NSImage {
        guard form == .pane, let tab, let browser, let paneFrame else { return image }
        return SplitPaneFlight.picture(image, of: tab, in: browser, size: paneFrame.size)
    }

    /// The row the hand holds, or the card of its page over the pages: the
    /// same layers, drawn from one to the other.
    private func shape(_ form: Form) {
        guard self.form != form else { return }
        self.form = form
        let started = Meter.start()
        defer { Meter.note(.shape, since: started) }
        let pill = form == .pill
        let pane = form == .pane
        let shelf = form == .shelf
        let size = pill ? home.size : shelf ? CGSize(width: MinimizedSplitShelf.previewWidth, height: MinimizedSplitShelf.cardHeight) : pane ? paneCardSize : Card.size
        // Keep the preview's four-dot grip under the pointer as the card
        // changes size. A parked card should not jump from the shelf item's
        // middle to the middle of the page preview.
        let previewGrip = CGPoint(x: Card.grip.x * size.width / Card.size.width,
                                  y: Card.grip.y * size.width / Card.size.width)
        let at = pill ? grip : (shelf ? previewGrip : Card.grip)
        let top = pill ? home.height : shelf || pane ? 0 : Card.band
        let corner = pill || shelf ? Radius.control : Radius.surface
        CATransaction.begin()
        CATransaction.setAnimationDuration(shelf ? Beat.lift * 0.85 : pill ? Beat.back : Beat.lift)
        CATransaction.setAnimationTimingFunction(shelf ? Beat.shelf : Beat.arrive)
        card.frame = CGRect(x: -at.x, y: -at.y, width: size.width, height: size.height)
        card.cornerRadius = corner
        card.shadowPath = CGPath.rounded(CGRect(origin: .zero, size: size), corner: corner)
        card.backgroundColor = tab?.hasNativePage == true && (pane || shelf) ? nil : ground
        clip.frame = CGRect(origin: .zero, size: size)
        clip.cornerRadius = corner
        band.frame = CGRect(x: 0, y: 0, width: size.width, height: top)
        mark.frame = CGRect(x: 8, y: (top - 16) / 2, width: 16, height: 16)
        title.frame = CGRect(x: 30, y: (top - titleLine) / 2, width: size.width - 38, height: titleLine)
        title.opacity = shelf || pane ? 0 : 1
        mark.opacity = pane ? 0 : 1
        band.opacity = pane ? 0 : 1
        mini.frame = shelf || pane ? CGRect(origin: .zero, size: size)
            : CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
        mini.opacity = pill ? 0 : 1
        sheet.frame = shelf || pane ? CGRect(origin: .zero, size: size)
            : CGRect(x: 0, y: 0, width: size.width, height: size.width * TabGlance.still / TabGlance.width)
        sheet.contentsGravity = shelf ? .resizeAspectFill : .resize
        if let latestPreview,
           let bitmap = previewPicture(latestPreview, for: form).cgImage(forProposedRect: nil, context: nil, hints: nil) {
            sheet.contents = bitmap
        }
        shelfMark.frame = CGRect(x: 6, y: (size.height - 18) / 2, width: 18, height: 18)
        shelfMark.opacity = shelf ? 1 : 0
        let gripCenter = shelf ? previewGrip : Card.grip
        dragGrip.frame = CGRect(x: gripCenter.x - 5, y: gripCenter.y - 5, width: 10, height: 10)
        dragGrip.opacity = pill ? 0 : 1
        CATransaction.commit()
    }

    /// Keep the card's page current while the hand is carrying it. The page
    /// itself remains in its existing stage; only this presentation bitmap
    /// is refreshed, and a parked pane gets the latest frame on landing.
    private func nextPreview(for tab: Tab) async -> NSImage? {
        if tab.routineSheet != nil {
            return nativeBasePreview ?? latestPreview
        }
        if tab.note != nil {
            guard let base = nativeBasePreview ?? latestPreview,
                  let noteWeb = tab.note?.editor?.web,
                  let browser,
                  let content = (BrowserWindows.shared.window(for: browser) ?? Links.window)?.contentView,
                  let sourceFrame
            else {
                return sourceFrame.map { SplitPaneFlight.placeholder(tab, size: $0.size) }
                    ?? nativeBasePreview ?? latestPreview
            }
            let shot = await withCheckedContinuation { continuation in
                let configuration = WKSnapshotConfiguration()
                configuration.afterScreenUpdates = false
                noteWeb.takeSnapshot(with: configuration) { image, _ in
                    continuation.resume(returning: image)
                }
            }
            guard let shot else { return base }
            let bodyFrame = noteWeb.convert(noteWeb.bounds, to: nil).flippedIn(content)
            let body = CGRect(x: bodyFrame.minX - sourceFrame.minX,
                              y: bodyFrame.minY - sourceFrame.minY,
                              width: bodyFrame.width, height: bodyFrame.height)
            guard body.width > 0, body.height > 0,
                  body.intersects(CGRect(origin: .zero, size: sourceFrame.size)) else { return base }
            let composed = NSImage(size: sourceFrame.size)
            composed.lockFocusFlipped(true)
            base.draw(in: CGRect(origin: .zero, size: sourceFrame.size), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            shot.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1,
                      respectFlipped: true, hints: nil)
            composed.unlockFocus()
            return composed
        }
        return await withCheckedContinuation { continuation in
            let width = sourceFrame.map { min(1440, max(720, $0.width * 1.5)) } ?? 900
            tab.glance(width: width) { image in
                continuation.resume(returning: image)
            }
        }
    }

    private func followLivePreview(_ tab: Tab) {
        stopLivePreview()
        let turn = livePreviewTurn
        let id = tab.id
        livePreviewTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.tab?.id == id, self.livePreviewTurn == turn,
                      let carried = self.tab else { return }
                let image = await self.nextPreview(for: carried)
                guard self.tab?.id == id, self.livePreviewTurn == turn else { return }
                if let image {
                    self.latestPreview = image
                    let displayed = self.previewPicture(image, for: self.form ?? .pill)
                    guard let bitmap = displayed.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.sheet.contents = bitmap
                    CATransaction.commit()
                    self.browser?.splitShots[id] = image
                }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }

    private func stopLivePreview() {
        livePreviewTurn += 1
        livePreviewTask?.cancel()
        livePreviewTask = nil
    }

    /// The layers made up once for this tab, in the window's light or dark.
    private func dress(_ tab: Tab, in sky: Sky) {
        guard let layer = sky.layer else { return }
        let scale = sky.window?.backingScaleFactor ?? 2
        sky.effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let accent = NSColor.controlAccentColor
            ground = Palette.NS.ground.cgColor
            quiet = Palette.NS.ink.withAlphaComponent(0.1).cgColor
            // A blank page's ground, a shade off the window's, as Arc's
            // empty half is.
            blank = Palette.NS.ground.withAlphaComponent(0.55).cgColor

            zone.frame = .zero
            zone.opacity = 0
            zone.cornerRadius = Backdrop.corner
            zone.cornerCurve = .continuous
            zone.borderColor = accent.cgColor
            zone.borderWidth = 1.5
            zone.masksToBounds = true
            tint.backgroundColor = accent.withAlphaComponent(0.08).cgColor
            zone.addSublayer(tint)
            // The tab's mark, large and faint, in the middle of where it goes.
            badge.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
            badge.cornerRadius = 7
            badge.masksToBounds = true
            badge.contentsGravity = .resizeAspect
            badge.contentsScale = scale
            let icon = Self.dragIcon(tab, appearance: sky.effectiveAppearance)
            badge.contents = icon
            badge.backgroundColor = tab.icon == nil ? Palette.NS.ink.withAlphaComponent(0.08).cgColor : nil
            badge.opacity = 0.45
            zone.addSublayer(badge)

            veil.backgroundColor = ground
            veil.opacity = 0
            veil.cornerRadius = Backdrop.corner
            veil.cornerCurve = .continuous
            layer.addSublayer(veil)
            layer.addSublayer(zone)

            card.backgroundColor = tab.hasNativePage ? nil : ground
            card.cornerCurve = .continuous
            card.borderColor = accent.cgColor
            card.borderWidth = 0
            card.shadowColor = NSColor.black.cgColor
            card.shadowOpacity = 0.2
            card.shadowRadius = 11
            card.shadowOffset = CGSize(width: 0, height: 8)
            card.opacity = 1
            clip.masksToBounds = true
            clip.cornerCurve = .continuous
            band.backgroundColor = nil
            mark.contentsGravity = .resizeAspect
            mark.contentsScale = scale
            mark.cornerRadius = 4
            mark.masksToBounds = true
            mark.contents = icon
            mark.backgroundColor = tab.icon == nil ? Palette.NS.ink.withAlphaComponent(0.06).cgColor : nil
            title.contentsScale = scale
            title.font = titleFont
            title.fontSize = titleFont.pointSize
            title.foregroundColor = Palette.NS.ink.cgColor
            title.truncationMode = .end
            title.string = tab.label
            sourcePlaceholder.backgroundColor = nil
            sourcePlaceholder.cornerRadius = Backdrop.corner
            sourcePlaceholder.cornerCurve = .continuous
            sourcePlaceholder.borderColor = nil
            sourcePlaceholder.borderWidth = 0
            sourcePlaceholder.opacity = 0
            shelfMark.contentsGravity = .resizeAspect
            shelfMark.contentsScale = scale
            shelfMark.cornerRadius = 4
            shelfMark.masksToBounds = true
            shelfMark.contents = icon
            shelfMark.backgroundColor = tab.icon == nil ? Palette.NS.ink.withAlphaComponent(0.06).cgColor : nil
            shelfMark.opacity = 0
            band.opacity = 1
            // Its page: the picture TabGlance keeps of the tab's top, on the
            // page's own ground below it.
            mini.masksToBounds = true
            mini.backgroundColor = tab.hasNativePage ? nil : StageView.fill(under: nil, shade: tab.shade, tone: nil).cgColor
            mini.borderWidth = 0
            sheet.contentsGravity = .resize
            sheet.contentsScale = scale
            latestPreview = nativeBasePreview
                ?? browser?.splitShots[tab.id]
                ?? tab.splitPreview
                ?? browser?.glance.stills[tab.id]
                ?? (tab.hasNativePage
                    ? SplitPaneFlight.placeholder(tab, size: sourceFrame?.size ?? CGSize(width: 480, height: 720))
                    : tab.cover)
            sheet.contents = latestPreview.flatMap { previewPicture($0, for: .pill).cgImage(forProposedRect: nil, context: nil, hints: nil) }
            for sub in [band, mini] where sub.superlayer !== clip { clip.addSublayer(sub) }
            for sub in [mark, title] where sub.superlayer !== band { band.addSublayer(sub) }
            if sheet.superlayer !== mini { mini.addSublayer(sheet) }
            if shelfMark.superlayer !== clip { clip.addSublayer(shelfMark) }
            let gripPath = CGMutablePath()
            for y in [CGFloat(1), 6] {
                for x in [CGFloat(1), 6] {
                    gripPath.addEllipse(in: CGRect(x: x, y: y, width: 3, height: 3))
                }
            }
            dragGrip.path = gripPath
            dragGrip.fillColor = Palette.NS.ink.withAlphaComponent(0.72).cgColor
            dragGrip.opacity = 0
            if dragGrip.superlayer !== clip { clip.addSublayer(dragGrip) }
            if sourcePlaceholder.superlayer !== layer { layer.addSublayer(sourcePlaceholder) }
            sheet.opacity = 1
            if clip.superlayer !== card { card.addSublayer(clip) }
            if card.superlayer !== hand { hand.addSublayer(card) }
            hand.frame = .zero
            layer.addSublayer(hand)
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The pill as the row stood, under the hand, before anything moves.
        form = nil
        shape(.pill)
        title.opacity = 1
        shelfMark.opacity = 0
        form = .pill
        card.removeAllAnimations()
        for sub in [clip, band, mark, shelfMark, dragGrip, title, mini, sheet, sourcePlaceholder] { sub.removeAllAnimations() }
        CATransaction.commit()
    }

    /// Leave a blank pane in the split while its live picture follows the
    /// pointer. The stage underneath stays mounted and keeps its state.
    private func setSourcePlaceholder(_ visible: Bool) {
        guard let sourceFrame, tab != nil else {
            sourcePlaceholder.opacity = 0
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.dim)
        CATransaction.setAnimationTimingFunction(Beat.arrive)
        sourcePlaceholder.frame = sourceFrame
        sourcePlaceholder.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    private var ground: CGColor = NSColor.white.cgColor
    /// The empty half's hairline, and its ground.
    private var quiet: CGColor = NSColor.black.withAlphaComponent(0.1).cgColor
    private var blank: CGColor = NSColor.black.withAlphaComponent(0.06).cgColor

    // MARK: - letting go

    private struct Landing {
        let tab: Tab?
        let drop: Drop
        let card: CGRect
        let from: CGRect?
    }

    private var landing: Landing?

    /// The floating card's release frame, used to begin a park flight where
    /// the pointer let go instead of at the pane's former location.
    var parkingDropFrame: CGRect? {
        guard let landing, case .park(_) = landing.drop else { return nil }
        return landing.from
    }

    private var carriedFrame: CGRect? {
        guard let layer = sky?.layer, card.superlayer != nil else { return nil }
        let frame = card.convert(card.bounds, to: layer)
        return frame.width > 0 && frame.height > 0 ? frame : nil
    }

    /// The browser has made the pair: the card grows into its half, a half
    /// it took the place of flies back into its row, and once the page
    /// under the card has drawn at its size, the card and the zone fade.
    func land() {
        let started = Meter.start()
        defer { Meter.note(.land, since: started) }
        guard let landing, let sky, let browser else { self.landing = nil; fadeOut(after: 0); return }
        self.landing = nil
        // The browser didn't make the pair: the card goes home, the page
        // takes its width back.
        let made: Bool = {
            guard let id = landing.tab?.id else { return false }
            if case .swap = landing.drop { return true }
            // Kept tabs and pins join as copies of their pages.
            if case .park(_) = landing.drop {
                return browser.pendingPane == id || browser.minimizedPanes.contains { member in
                    member == id || browser.tab(id: member)?.carriedFrom == id
                }
            }
            let joined = browser.stagePair?.members.first { member in
                member == id || browser.tab(id: member)?.carriedFrom == id
            }
            if case .insert(_) = landing.drop { return joined.map { browser.stagePair?.visible.contains($0) == true } == true }
            if case .detach = landing.drop { return browser.pair(of: id) == nil }
            if case .open = landing.drop { return browser.activeID == id }
            if case .chat = landing.drop { return true }
            // Beside: a pin or a kept tab is paired as a copy of itself.
            if case .beside = landing.drop { return browser.stagePair != nil }
            // In place of a half: a pin's copy took it, the half gone.
            if case .instead(let half) = landing.drop, landing.tab?.pin != nil {
                return browser.stagePair.map { !$0.contains(half) } ?? false
            }
            return browser.pair(of: id) != nil
        }()
        guard made else {
            tab = landing.tab
            goHome()
            tab = nil
            return
        }
        roomed = nil
        slid = nil
        switch landing.drop {
        case .park(_), .insert(_):
            // The pane flight takes over from the drag card.
            showZone(nil)
            sky.clear()
            fadeOut(after: 0)
            return
        case .open, .chat, .detach:
            // Opened, or given to the chat: the card fades where it is.
            showZone(nil)
            CATransaction.begin()
            CATransaction.setAnimationDuration(Beat.dim)
            card.opacity = 0
            CATransaction.commit()
            fadeOut(after: Beat.dim)
            return
        case .swap:
            // The live cards carry their bands and pages together.
            dim(nil, of: landing.tab?.id ?? UUID())
            showZone(nil)
            ownVeil(false)
            fadeOut(after: 0)
            return
        case .instead(let id):
            if let source = landing.tab?.id, browser.stagePair?.contains(source) == true,
               browser.stagePair?.contains(id) == true {
                showZone(nil)
                ownVeil(false)
                fadeOut(after: 0)
                return
            }
            fly(id, from: landing.card, in: sky)
        case .beside:
            break
        }
        // The zone stays, solid, until the page under it has drawn.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zone.backgroundColor = ground
        veil.opacity = 0
        // The card taken off the hand where it is.
        let now = card.convert(card.bounds, to: sky.layer)
        card.removeFromSuperlayer()
        card.frame = now
        sky.layer?.addSublayer(card)
        CATransaction.commit()
        let to = landing.card
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.land)
        CATransaction.setAnimationTimingFunction(Reshape.Pace.reshape.timing)
        card.frame = to
        Self.from(now, on: card)
        card.cornerRadius = Backdrop.corner
        card.borderWidth = 0
        card.shadowOpacity = 0
        card.shadowPath = CGPath.rounded(CGRect(origin: .zero, size: to.size), corner: Backdrop.corner)
        clip.frame = CGRect(origin: .zero, size: to.size)
        clip.cornerRadius = Backdrop.corner
        band.frame = CGRect(x: 0, y: 0, width: to.width, height: 0)
        mini.frame = CGRect(origin: .zero, size: to.size)
        sheet.frame = CGRect(x: 0, y: 0, width: to.width, height: to.width * TabGlance.still / TabGlance.width)
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.dim)
        band.opacity = 0
        CATransaction.commit()
        // The picture was taken at another width: over the second half of
        // the way it gives way to the page's own ground, which the page then
        // comes up on, rather than a small copy of it lingering.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + Beat.land * 0.5
        fade.duration = Beat.land * 0.5
        fade.fillMode = .backwards
        sheet.add(fade, forKey: "fade")
        sheet.opacity = 0
        // Gone once the landing is over, the pair has settled and WebKit has
        // put the page on screen at its size; in any case after a second.
        let tab = landing.tab
        let begun = CACurrentMediaTime()
        func check() {
            let done = !browser.splitting && CACurrentMediaTime() - begun >= Beat.land
            guard done || CACurrentMediaTime() - begun > 1.2 * Self.slow else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { check() }
                return
            }
            if let web = tab?.webKitOnly("WebKit split-transition snapshots", build: false) {
                StageView.afterNextDrawing(web) { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { self.fadeOut(after: 0) } }
            } else {
                fadeOut(after: 0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Beat.land) { check() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4 * Self.slow) { [weak self] in self?.fadeOut(after: 0) }
    }

    /// A layer just moved to another parent, drawn to its new frame from
    /// `rect`, in the new parent's space. Left to itself, Core Animation
    /// draws it from where it was shown last, which is where it stood in
    /// its old parent's space: the card went up to the window's top left,
    /// over the row of tabs, and grew into its half from there. Within the
    /// transaction under way, on its curve.
    private static func from(_ rect: CGRect, on layer: CALayer) {
        let duration = CATransaction.animationDuration()
        let timing = CATransaction.animationTimingFunction()
        for (key, value) in [("position", NSValue(point: CGPoint(x: rect.midX, y: rect.midY))),
                             ("bounds", NSValue(rect: CGRect(origin: .zero, size: rect.size)))] {
            let move = CABasicAnimation(keyPath: key)
            move.fromValue = value
            move.duration = duration
            move.timingFunction = timing
            layer.add(move, forKey: key)
        }
    }

    /// The card goes back into its row the way it came, and fades there.
    private func goHome() {
        setSourcePlaceholder(false)
        if roomed != nil { giveRoomBack() } else { showZone(nil) }
        dim(nil, of: tab?.id ?? UUID())
        guard let sky else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let now = card.convert(card.bounds, to: sky.layer)
        card.removeFromSuperlayer()
        card.frame = now
        sky.layer?.addSublayer(card)
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Beat.home)
        CATransaction.setAnimationTimingFunction(Beat.arrive)
        card.frame = home
        Self.from(now, on: card)
        card.cornerRadius = Radius.control
        card.borderWidth = 0
        card.shadowOpacity = 0
        card.shadowPath = CGPath.rounded(CGRect(origin: .zero, size: home.size), corner: Radius.control)
        clip.frame = CGRect(origin: .zero, size: home.size)
        clip.cornerRadius = Radius.control
        band.frame = CGRect(origin: .zero, size: home.size)
        mark.frame = CGRect(x: 8, y: (home.height - 16) / 2, width: 16, height: 16)
        title.frame = CGRect(x: 30, y: (home.height - titleLine) / 2, width: home.width - 38, height: titleLine)
        title.opacity = 1
        shelfMark.opacity = 0
        mini.frame = CGRect(x: 0, y: home.height, width: home.width, height: 0)
        mini.opacity = 0
        form = .pill
        CATransaction.commit()
        fadeOut(after: Beat.home * 0.6)
    }

    /// Everything the deck shows faded, and the deck taken down.
    private func fadeOut(after delay: CFTimeInterval) {
        guard let sky else { return }
        let go: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.sky === sky, self.landing == nil, self.tab == nil else { return }
            self.sky = nil
            sky.fade(Beat.dim)
            // Room the browser never took over (no pair made): given back.
            if let browser = self.browser, browser.splitRoomAsked != nil { browser.previewSplit(nil) }
            if let preview = self.browser?.splitPreview, preview.warm {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { preview.warm = false }
            }
            // A slide the layout never took over: given back.
            for stage in self.stages.values where stage.previewing != nil { stage.preview(nil, duration: Beat.back, timing: Beat.arrive) }
            for paper in self.papers where paper.previewing != nil { paper.preview(nil, duration: Beat.back, timing: Beat.arrive) }
            self.stages = [:]
            self.papers = []
        }
        if delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: go) } else { go() }
    }

    /// The two halves' pictures carried from their old places to their
    /// new ones, the pages already laid out there underneath.
    private func carrySwap(in sky: Sky) {
        guard let browser, let layer = sky.layer, let pair = browser.stagePair else { fadeOut(after: 0); return }
        let ids = [pair.first, pair.second]
        var flyers: [CALayer] = []
        // The pages are laid out in their new places at once, under the
        // pictures on their way there: where a picture doesn't cover yet,
        // the page it is bringing showed through already there, the same
        // page twice. Both places are covered in the ground until the
        // pictures have landed and gone.
        for page in ids.compactMap({ pageFrames[$0] }) {
            let cover = CALayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cover.frame = page
            cover.backgroundColor = ground
            cover.cornerRadius = Backdrop.corner
            cover.cornerCurve = .continuous
            cover.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            layer.addSublayer(cover)
            CATransaction.commit()
        }
        for id in ids {
            guard let from = pageFrames[id], let other = pageFrames[ids.first { $0 != id }!], let picture = shots[id] else { continue }
            // Its new place: where the other half's page was, at its own
            // width, the halves' widths having changed places too.
            let to = CGRect(x: from.minX < other.minX ? other.maxX - from.width : other.minX, y: from.minY, width: from.width, height: from.height)
            let flyer = CALayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flyer.frame = from
            flyer.contents = picture
            flyer.contentsGravity = .resizeAspectFill
            flyer.masksToBounds = true
            flyer.cornerRadius = Backdrop.corner
            flyer.cornerCurve = .continuous
            flyer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            layer.addSublayer(flyer)
            CATransaction.commit()
            // Drawn explicitly: a layer put in in this same pass has nothing
            // on screen yet for an implicit animation to start from.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flyer.frame = to
            CATransaction.commit()
            for (key, from, to) in [("position", NSValue(point: CGPoint(x: from.midX, y: from.midY)), NSValue(point: CGPoint(x: to.midX, y: to.midY))),
                                    ("bounds.size", NSValue(size: from.size), NSValue(size: to.size))] {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = from
                animation.toValue = to
                animation.duration = Beat.land
                animation.timingFunction = Reshape.Pace.reshape.timing
                flyer.add(animation, forKey: key)
            }
            flyers.append(flyer)
        }
        shots = [:]
        pageFrames = [:]
        let webs = ids.compactMap { id in browser.tabs.first { $0.id == id }?.webKitOnly("WebKit split-transition snapshots", build: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Beat.land) { [weak self] in
            var left = webs.count
            let done = { self?.fadeOut(after: 0) }
            guard left > 0 else { done(); return }
            for web in webs {
                StageView.afterNextDrawing(web) {
                    left -= 1
                    if left == 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { done() } }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Beat.land + 1) { [weak self] in self?.fadeOut(after: 0) }
    }

    private static func flipped(_ rect: CGRect, in content: NSView?) -> CGRect {
        guard let content else { return rect }
        return rect.flippedIn(content)
    }

    // MARK: - a half going back to its row

    /// Template marks need their foreground baked in before being placed in
    /// a layer. A raw CGImage otherwise draws the note's black template ink.
    private static func dragIcon(_ tab: Tab, appearance: NSAppearance) -> CGImage? {
        guard let icon = tab.displayIcon else { return nil }
        var result: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let image: NSImage
            if icon.isTemplate || tab.note != nil {
                let size = NSSize(width: 20, height: 20)
                let ink = NSColor.labelColor
                image = NSImage(size: size, flipped: false) { rect in
                    icon.draw(in: rect)
                    ink.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
            } else {
                image = icon
            }
            result = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return result
    }

    /// A picture of a half on screen, kept for its flight home.
    private func picture(of id: Tab.ID) {
        // Notes have their own WebKit editor rather than a browser page.
        // Capture it for the same carry and return animation as a web tab.
        if shots[id] == nil, let web = browser?.tabs.first(where: { $0.id == id })?.note?.editor?.web,
           web.window != nil, web.bounds.width > 0 {
            let shot = WKSnapshotConfiguration()
            shot.afterScreenUpdates = false
            shot.snapshotWidth = NSNumber(value: Double(web.bounds.width))
            web.takeSnapshot(with: shot) { [weak self] image, _ in
                guard let self, let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                self.shots[id] = picture
            }
            return
        }
        // Chromium's page is a picture of its own compositor frame, whichever
        // engine draws it (PageHandle.snapshot).
        if shots[id] == nil, let page = browser?.tabs.first(where: { $0.id == id })?.builtPage, page.engine == .chromium,
           page.window != nil, page.bounds.width > 0 {
            page.snapshot(PageShot(width: page.bounds.width, afterUpdates: false)) { [weak self] image, _ in
                guard let self, let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                self.shots[id] = picture
            }
            return
        }
        guard shots[id] == nil, let web = browser?.tabs.first(where: { $0.id == id })?.webKitOnly("WebKit split-transition snapshots", build: false), web.window != nil, web.bounds.width > 0 else { return }
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = false
        shot.snapshotWidth = NSNumber(value: Double(web.bounds.width))
        web.takeSnapshot(with: shot) { [weak self] image, _ in
            guard let self, let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self.shots[id] = picture
        }
    }

    /// A half on screen about to leave its pair by its cross: its picture
    /// taken now, while the pointer is on the cross, for the flight.
    func ready(_ id: Tab.ID, in browser: Browser) {
        self.browser = browser
        picture(of: id)
    }

    /// The half `id`, from where it is drawn, flown into its row and faded
    /// there, over whatever takes its place.
    private func fly(_ id: Tab.ID, from rect: CGRect, in sky: Sky) {
        guard let browser, let layer = sky.layer else { return }
        let flyer = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flyer.frame = rect
        flyer.cornerRadius = Backdrop.corner
        flyer.cornerCurve = .continuous
        flyer.masksToBounds = true
        flyer.backgroundColor = ground
        flyer.contentsGravity = .resizeAspectFill
        flyer.contents = shots[id]
        shots[id] = nil
        if flyer.contents == nil, let tab = browser.tabs.first(where: { $0.id == id }) {
            flyer.contents = Self.dragIcon(tab, appearance: sky.effectiveAppearance)
            flyer.contentsGravity = .center
        }
        // Under the card landing in its place, over the zone.
        layer.insertSublayer(flyer, above: zone)
        CATransaction.commit()
        // Its row as the list now draws it, a frame on, once laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30 * Self.slow) { [weak self] in
            let to = browser.keySky.place(id) ?? CGRect(x: rect.midX, y: rect.minY, width: 1, height: 1)
            Self.send(flyer, to: to, duration: Beat.fly) { flyer.removeFromSuperlayer() }
            _ = self
        }
    }

    /// `layer` drawn into `to`, fading over the last third of the way.
    private static func send(_ layer: CALayer, to: CGRect, duration: CFTimeInterval, done: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(Reshape.Pace.reshape.timing)
        CATransaction.setCompletionBlock(done)
        layer.frame = to
        layer.cornerRadius = Radius.control
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.66, 1]
        fade.duration = duration
        layer.add(fade, forKey: "fade")
        layer.opacity = 0
        CATransaction.commit()
    }

    /// Where a tab's page is drawn in the window, from its top left.
    static func pageFrame(of id: Tab.ID) -> CGRect? {
        guard let content = Links.window?.contentView else { return nil }
        var queue = [content]
        while let view = queue.popLast() {
            if let stage = view as? StageView, stage.shows == id, stage.window != nil {
                return stage.convert(stage.bounds, to: nil).offsetBy(dx: 0, dy: 0).flippedIn(content)
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// A half leaving its pair by its cross: its picture flown into its row
    /// while the other takes the width (Browser.leaveSplit).
    func flyHome(_ id: Tab.ID, from rect: CGRect, in browser: Browser) {
        guard let content = Links.window?.contentView else { return }
        self.browser = browser
        let own = sky == nil
        let sky = self.sky ?? Sky.over(content)
        if own { self.sky = sky; sky.take(); dressGround(sky) }
        fly(id, from: rect, in: sky)
        if own {
            let turn = sky.turn
            DispatchQueue.main.asyncAfter(deadline: .now() + Beat.fly + 0.1) { [weak self] in
                guard let self, self.tab == nil, self.landing == nil, self.sky === sky, sky.turn == turn else { return }
                self.sky = nil
                sky.clear()
            }
        }
    }

    private func dressGround(_ sky: Sky) {
        sky.effectiveAppearance.performAsCurrentDrawingAppearance { ground = Palette.NS.ground.cgColor }
        zone.opacity = 0
        sky.layer?.addSublayer(zone)
    }

    /// The window's layer for the deck put there ahead, when the window
    /// has settled, so the first drag doesn't pay for it.
    static func warm() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let content = Links.window?.contentView else { return }
            _ = Sky.over(content)
        }
    }

    // MARK: - measured, for the bench

    /// The main thread's time in each part of a drag, in a test world.
    @MainActor enum Meter {
        enum Part: String, CaseIterable { case begin, move, aim, shape, land }
        static var on = Store.testing
        private(set) static var spent: [Part: (count: Int, ms: Double, most: Double)] = [:]

        static func start() -> Double { on ? Bench.mainCPU() : 0 }

        static func note(_ part: Part, since: Double) {
            guard on else { return }
            let ms = Bench.mainCPU() - since
            let was = spent[part] ?? (0, 0, 0)
            spent[part] = (was.count + 1, was.ms + ms, max(was.most, ms))
        }

        static func reset() { spent = [:] }

        static var report: [String: Any] {
            Dictionary(uniqueKeysWithValues: spent.map { part, value in
                (part.rawValue, ["count": value.count, "mean_ms": (value.ms / Double(max(1, value.count)) * 1000).rounded() / 1000, "most_ms": (value.most * 1000).rounded() / 1000])
            })
        }
    }

    /// What the deck has on screen, for the bench.
    var report: [String: Any] {
        [
            "active": active,
            "landing": landing != nil,
            "sky": sky != nil,
            "card": "\(card.frame)",
            "zone": "\(zone.frame) \(zone.opacity)",
            "aim": aim ?? -1,
            "over": overPages,
            "shots": shots.count,
            "pageFrames": pageFrames.count,
            "canCarrySwap": canCarrySwap,
            "stages": stages.count,
            "roomed": roomed.map { "\($0)" } ?? "",
            // Where the page carried by Core Animation is held, in the
            // window's points from its left: x, width.
            "slid": slid.flatMap { stages[$0]?.previewing }.map { [Double($0.minX), Double($0.width)] } ?? [],
        ]
    }

    /// The deck's own view, over the whole window, in the same space as
    /// SwiftUI's frames, from the top left; the hand passes through it.
    final class Sky: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Over the SwiftUI window, beside it rather than in it: a view
        /// added into the hosting view is drawn under what SwiftUI draws.
        /// One for the window, kept: put there the first time, it cost the
        /// main thread some 6 ms; at rest it is an empty layer, drawn by
        /// nobody (`warm`).
        static func over(_ content: NSView) -> Sky {
            var top: NSView = content
            while let up = top.superview { top = up }
            if let kept, kept.superview === top { return kept }
            let sky = Sky(frame: top.convert(content.bounds, from: content))
            sky.autoresizingMask = [.width, .height]
            top.addSubview(sky, positioned: .above, relativeTo: nil)
            kept = sky
            return sky
        }

        private static weak var kept: Sky?

        /// Counts who has it: a fade finishing clears only its own turn.
        private(set) var turn = 0

        /// Taken for a drag or a flight: whatever an earlier one left, gone.
        func take() {
            turn += 1
            clear()
        }

        func clear() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.removeAnimation(forKey: "fade")
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer?.opacity = 1
            CATransaction.commit()
        }

        func fade(_ duration: CFTimeInterval) {
            let turn = self.turn
            // A view's own layer takes no implicit animation: the fade is
            // spelled out.
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.turn == turn else { return }
                self.clear()
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = duration
            layer?.opacity = 0
            layer?.add(fade, forKey: "fade")
            CATransaction.commit()
        }
    }
}

/// A split pane's picture travels independently of the live page. Only the
/// picture is animated; the page gets its final size once, behind the flight.
@MainActor
final class SplitPaneFlight {
    static let duration: TimeInterval = 0.48
    private static let log = Logger(subsystem: "dev.serafim.fast", category: "SplitFlight")

    private func skipped(_ reason: String) -> Bool {
        Self.log.notice("Flight skipped: \(reason, privacy: .public)")
        return false
    }
    private var shelf: CGRect = .zero
    private var rail: CGRect = .zero
    private var order: [Tab.ID] = []
    private var cards: [Tab.ID: CGRect] = [:]
    private var overlay: PaneFlightCanvas?
    private var strips: [CALayer] = []
    private var preview: CALayer?
    private var flyingID: Tab.ID?
    private var minimizingFlight = false
    private weak var window: NSWindow?
    private var fallbackRail: CGRect = .zero
    private weak var groupDoorAnchor: NSView?

    /// Geometry can arrive after the user presses Minimize or Restore.
    /// Keep a reserved lane even before the shelf's geometry callback runs.
    func prepare(window: NSWindow?, band: CGFloat) {
        if let previous = self.window, previous !== window {
            rail = .zero
            shelf = .zero
            groupDoorAnchor = nil
            cards = [:]
        }
        self.window = window
        if let content = window?.contentView {
            fallbackRail = CGRect(x: MinimizedSplitShelf.margin, y: band + MinimizedSplitShelf.margin,
                                  width: max(0, content.bounds.width - 2 * MinimizedSplitShelf.margin - SplitAddDoor.topWidth - SplitAddDoor.shelfGap),
                                  height: MinimizedSplitShelf.cardHeight)
        } else {
            fallbackRail = .zero
        }
    }

    /// Native pages show the space through their surfaces. Give the flying
    /// image the same translucent edge and veil so even an empty note has
    /// a visible silhouette against the other pane.
    private static func nativeSurface(size: CGSize, dark: Bool, veil: CGFloat) {
        let bounds = CGRect(origin: .zero, size: size)
        NSGraphicsContext.current?.cgContext.clear(bounds)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: Backdrop.corner, yRadius: Backdrop.corner)
        let ink = dark ? NSColor.white : NSColor.black
        // Resolve the ground explicitly. The window's AppKit appearance can
        // be light while the note inherits a dark scheme from the space.
        (dark ? NSColor(calibratedWhite: 0.11, alpha: veil)
              : NSColor(calibratedWhite: 1, alpha: veil)).setFill()
        shape.fill()
        ink.withAlphaComponent(0.22).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let rule = NSBezierPath()
        rule.move(to: CGPoint(x: 1, y: 36))
        rule.line(to: CGPoint(x: max(1, size.width - 1), y: 36))
        ink.withAlphaComponent(0.12).setStroke()
        rule.stroke()
    }

    /// The Note editor's translucent ground, with no captured workspace
    /// behind it. The live editor contents can then be drawn over this.
    static func surface(size: CGSize, dark: Bool) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocusFlipped(true)
        nativeSurface(size: size, dark: dark, veil: ChatColumnGround.veil)
        let ink = dark ? NSColor.white : NSColor.black
        ("Aa   ✓   ▦   ▤" as NSString).draw(
            in: CGRect(x: max(8, size.width - 125), y: 9, width: 120, height: 24),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
        image.unlockFocus()
        return image
    }

    /// Web snapshots contain the document only. Carry its actual browser
    /// band in the same picture so it cannot arrive a frame after the page.
    static func picture(_ page: NSImage, of tab: Tab, in browser: Browser, size: CGSize) -> NSImage {
        guard !tab.hasNativePage, size.width > 0, size.height > 0 else { return page }
        let height = min(size.height, AddressBar.height(sidebar: browser.prefs.sidebar, carded: true))
        let tone = tab.tone.map { Tone($0) }
        // The live band contains AppKit hit targets, which ImageRenderer
        // cannot draw. Render only its visual elements for the moving image.
        let ink = (tone?.scheme ?? .dark) == .dark ? Color.white : Color.black
        let bar = ZStack {
            (tone?.color ?? Palette.ground)
            Text(tab.address?.host() ?? tab.label)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, min(100, size.width * 0.25))
            HStack(spacing: 12) {
                SplitGrip()
                Image(systemName: "chevron.left")
                Image(systemName: "chevron.right").opacity(0.5)
                if size.width >= 400 { Image(systemName: "arrow.clockwise") }
                Spacer(minLength: 0)
                if size.width >= 400 {
                    Image(systemName: "camera")
                    Image(systemName: "slider.horizontal.3")
                }
                Image(systemName: "minus")
                Image(systemName: "xmark")
            }
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 12)
        }
        .foregroundStyle(ink)
        .frame(width: size.width, height: height)
        let renderer = ImageRenderer(content: bar)
        renderer.scale = 2
        guard let band = renderer.nsImage else { return page }
        let image = NSImage(size: size)
        image.lockFocusFlipped(true)
        page.draw(in: CGRect(x: 0, y: height, width: size.width, height: size.height - height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        band.draw(in: CGRect(x: 0, y: 0, width: size.width, height: height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        image.unlockFocus()
        return image
    }

    /// A page snapshot may arrive after takeoff. Use it if this pane is
    /// still on its way to the shelf, without restarting the animation.
    func updatePicture(_ image: NSImage, for id: Tab.ID) {
        guard flyingID == id, minimizingFlight, let bitmap = Self.bitmap(image) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setPicture(bitmap)
        CATransaction.commit()
    }

    /// A lightweight stand-in for a pane whose engine has no snapshot yet.
    static func placeholder(_ tab: Tab, size: CGSize = CGSize(width: 600, height: 400)) -> NSImage {
        if let routine = tab.routineDraft?.draft ?? tab.routineSheet?.routine {
            let image = NSImage(size: size)
            image.lockFocusFlipped(true)
            let dark = Links.window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            nativeSurface(size: size, dark: dark, veil: ChatColumnGround.veil)
            let ink = dark ? NSColor.white : NSColor.black
            let inset: CGFloat = 16
            let width = max(1, size.width - inset * 2)
            func words(_ text: String, y: CGFloat, weight: NSFont.Weight = .regular) {
                (text as NSString).draw(in: CGRect(x: inset, y: y, width: width, height: 24),
                                        withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: weight),
                                                         .foregroundColor: ink])
            }
            func field(_ text: String, y: CGFloat, height: CGFloat) {
                let box = NSBezierPath(roundedRect: CGRect(x: inset, y: y, width: width, height: height), xRadius: 8, yRadius: 8)
                ink.withAlphaComponent(0.04).setFill()
                box.fill()
                ink.withAlphaComponent(0.12).setStroke()
                box.stroke()
                (text as NSString).draw(in: CGRect(x: inset + 8, y: y + 8, width: max(1, width - 16), height: height - 16),
                                       withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
            }
            words("New Routine", y: 8)
            words("Tabs it works in", y: 52)
            words("Prompt", y: 102)
            field(routine.prompt, y: 124, height: 140)
            words("Name", y: 282)
            field(routine.title ?? "", y: 304, height: 36)
            words("Repeats", y: 358)
            field(routine.when, y: 380, height: 36)
            image.unlockFocus()
            return image
        }
        if let note = tab.note {
            let image = NSImage(size: size)
            image.lockFocusFlipped(true)
            let dark = note.editor?.dark ?? true
            nativeSurface(size: size, dark: dark, veil: ChatColumnGround.veil)
            let inset = max(36, (size.width - 850) / 2 + 36)
            let ink = dark ? NSColor.white : NSColor.labelColor
            ("Aa   ✓   ▦   ▤" as NSString).draw(
                in: CGRect(x: max(8, size.width - 125), y: 9, width: 120, height: 24),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
            let lines = note.text.components(separatedBy: .newlines)
            let width = max(1, size.width - inset * 2)
            let title = note.text.isEmpty ? "Jot something down..." : (lines.first ?? "")
            (title as NSString).draw(in: CGRect(x: inset, y: 62, width: width, height: 40),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: note.text.isEmpty ? 16 : 30, weight: .semibold),
                                                      .foregroundColor: ink])
            if lines.count > 1 {
                (lines.dropFirst().joined(separator: "\n") as NSString).draw(
                    in: CGRect(x: inset, y: 106, width: width, height: max(1, size.height - 132)),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: ink])
            }
            image.unlockFocus()
            return image
        }
        let image = NSImage(size: NSSize(width: 600, height: 400))
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 600, height: 400)).fill()
        let words = tab.note?.text.isEmpty == false ? tab.note!.text : tab.label
        (words as NSString).draw(in: NSRect(x: 24, y: 24, width: 552, height: 352),
                                 withAttributes: [.font: NSFont.systemFont(ofSize: 20),
                                                  .foregroundColor: NSColor.labelColor])
        image.unlockFocus()
        return image
    }

    func shelfArea(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        shelf = frame
    }

    /// The group chip floats over the split pages. Keep the pane click
    /// monitor from treating a hit on the chip as a click on the page below.
    func groupDoor(_ anchor: NSView?) {
        groupDoorAnchor = anchor
    }

    func shieldsGroupDoorClick(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let anchor = groupDoorAnchor, anchor.window === window,
              anchor.bounds.width > 0, anchor.bounds.height > 0,
              let content = window.contentView else { return false }
        let chip = anchor.convert(anchor.bounds, to: content)
        let click = content.convert(event.locationInWindow, from: nil)
        return chip
            .insetBy(dx: -1, dy: -1)
            .contains(click)
    }

    /// The reserved preview lane, measured from the window's top edge even
    /// when the shelf is not yet on screen. Add has its own fixed slot.
    func shelfRail(_ frame: CGRect) {
        guard frame.width > 0 else { return }
        rail = frame
    }

    var parkingTarget: CGRect? {
        guard rail.width >= MinimizedSplitShelf.previewWidth else { return nil }
        return CGRect(x: rail.maxX - MinimizedSplitShelf.previewWidth, y: rail.minY,
                      width: MinimizedSplitShelf.previewWidth, height: rail.height)
    }
    var parkingZone: CGRect { rail.insetBy(dx: 0, dy: -6) }

    /// Drop zones for every live insertion point in the parking row.
    func parkingInsertionZones(excluding moving: Tab.ID?) -> [CGRect] {
        let lane = shelf.width >= MinimizedSplitShelf.previewWidth ? shelf : rail
        guard lane.width > 0, lane.height > 0 else { return [] }
        let ids = order.filter { $0 != moving }
        let frames = ids.compactMap { cards[$0] }
        // Crossing each remaining card's center advances one insertion slot.
        var boundaries = [lane.minX] + frames.map(\.midX) + [lane.maxX]
        if frames.count != ids.count || !zip(boundaries, boundaries.dropFirst()).allSatisfy({ $0 < $1 }) {
            let slots = ids.count + 1
            boundaries = (0...slots).map { lane.minX + lane.width * CGFloat($0) / CGFloat(slots) }
        }
        return zip(boundaries, boundaries.dropFirst()).map { left, right in
            CGRect(x: left, y: lane.minY - 6, width: right - left, height: lane.height + 12)
        }
    }

    func shelfOrder(_ ids: [Tab.ID]) {
        order = ids
        cards = cards.filter { ids.contains($0.key) }
    }

    func clearShelf() {
        shelf = .zero
        groupDoorAnchor = nil
        order = []
        cards = [:]
    }

    func card(_ id: Tab.ID, at frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        cards[id] = frame
    }

    /// A pane's destination in the parking row. Its button need not have
    /// mounted yet: the viewport already excludes Add.
    private func target(_ id: Tab.ID, trailing: Bool = false, ids: [Tab.ID]? = nil) -> CGRect? {
        let reserved = rail.width >= MinimizedSplitShelf.previewWidth && rail.height > 0 ? rail : fallbackRail
        let lane = trailing ? reserved : (shelf.width >= MinimizedSplitShelf.previewWidth ? shelf : reserved)
        let order = ids ?? self.order
        guard lane.width >= MinimizedSplitShelf.previewWidth, lane.height > 0,
              let slot = order.firstIndex(of: id) else { return nil }
        if !trailing, let card = cards[id], lane.insetBy(dx: -1, dy: -1).contains(card) { return card }
        let width = MinimizedSplitShelf.previewWidth
        let step = width + MinimizedSplitShelf.spacing
        let x = lane.maxX - width - CGFloat(order.count - 1 - slot) * step
        let frame = CGRect(x: x, y: lane.minY, width: width, height: lane.height)
        // A scrolled-out card still needs a flight. Land at the nearest
        // visible edge rather than abandoning the animation.
        return CGRect(x: min(max(lane.minX, frame.minX), lane.maxX - width),
                      y: lane.minY, width: width, height: lane.height)
    }

    /// Start from the reserved lane immediately. Neither the web engine's
    /// snapshot nor SwiftUI's next shelf layout pass is required to fly.
    func minimize(_ id: Tab.ID, from frame: CGRect, order: [Tab.ID], image: NSImage,
                  landed: @escaping () -> Void) -> Bool {
        guard let destination = target(id, trailing: true, ids: order) else { return skipped("minimize shelf geometry") }
        return fly(id, image: image, from: frame, to: destination, minimizing: true, landed: landed)
    }

    func restore(_ id: Tab.ID, to frame: CGRect,
                 order: [Tab.ID], image: NSImage?, landed: @escaping () -> Void) -> Bool {
        // The hand chooses the destination slot. The flight always leaves
        // the parked card, even if the pointer was released over a pane.
        guard let from = target(id, ids: order) else { stop(); return skipped("restore shelf geometry") }
        guard let image else { stop(); return skipped("restore image") }
        return fly(id, image: image, from: from, to: frame, minimizing: false, landed: landed)
    }

    private func stop() {
        overlay?.removeFromSuperview()
        overlay = nil
        strips = []
        preview = nil
        flyingID = nil
        minimizingFlight = false
    }

    /// Some AppKit images have no direct CGImage representation. Rasterize
    /// those too, so the image representation cannot decide whether to fly.
    private static func bitmap(_ image: NSImage) -> CGImage? {
        if let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           bitmap.width > 0, bitmap.height > 0 { return bitmap }
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 1800 / max(size.width, size.height))
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height),
                   from: .zero, operation: .copy, fraction: 1)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private func fly(_ id: Tab.ID, image: NSImage, from: CGRect, to: CGRect, minimizing: Bool,
                     landed: @escaping () -> Void) -> Bool {
        stop()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return skipped("reduce motion") }
        guard from.width > 0, from.height > 0, to.width > 0, to.height > 0 else { return skipped("pane geometry") }
        guard let window, let content = window.contentView else { return skipped("window") }
        guard let bitmap = Self.bitmap(image) else { return skipped("image conversion") }
        // Use the same window surface as the tab deck. A child window can
        // appear a frame late or behind a native page, especially in full screen.
        var top = content
        while let parent = top.superview { top = parent }
        let canvas = PaneFlightCanvas(frame: top.convert(content.bounds, from: content))
        canvas.autoresizingMask = [.width, .height]
        canvas.wantsLayer = true
        top.addSubview(canvas, positioned: .above, relativeTo: nil)
        // AppKit may replace a view's backing layer when it joins a
        // layer-backed hierarchy. Animate only the layer attached to the
        // window, never the one the detached view happened to have.
        guard let layer = canvas.layer else { canvas.removeFromSuperview(); return skipped("window layer") }
        let height = content.bounds.height
        // Use one coordinate system for the overlay: Core Animation's
        // bottom-left coordinates. SwiftUI's global frames start at the top.
        layer.isGeometryFlipped = false
        layer.isOpaque = false
        layer.backgroundColor = NSColor.clear.cgColor
        overlay = canvas
        flyingID = id
        minimizingFlight = minimizing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var animations: [(CALayer, String, CAAnimation)] = []
        let full = minimizing ? from : to
        let shelf = minimizing ? to : from
        let small = shelf
        let card = CALayer()
        card.frame = CGRect(x: shelf.minX, y: height - shelf.maxY, width: shelf.width, height: shelf.height)
        card.contentsGravity = .resize
        card.cornerRadius = Radius.control
        card.cornerCurve = .continuous
        card.masksToBounds = true
        layer.addSublayer(card)
        preview = card
        // Blend into the cropped card only at the end of the flight. Keeping
        // each strip's image fixed avoids resampling the whole page per frame.
        let reveal = CAKeyframeAnimation(keyPath: "opacity")
        reveal.values = minimizing ? [0, 0, 1] : [1, 0, 0]
        reveal.keyTimes = minimizing ? [0, 0.86, 1] : [0, 0.14, 1]
        reveal.duration = Self.duration
        card.opacity = minimizing ? 1 : 0
        animations.append((card, "reveal", reveal))
        let count = min(48, bitmap.height)
        for index in 0..<count {
            let strip = CALayer()
            strip.contentsGravity = .resize
            strip.contentsScale = window.backingScaleFactor
            strips.append(strip)
            layer.insertSublayer(strip, below: card)
            let dissolve = CAKeyframeAnimation(keyPath: "opacity")
            dissolve.values = minimizing ? [1, 1, 0] : [0, 1, 1]
            dissolve.keyTimes = reveal.keyTimes
            dissolve.duration = Self.duration
            strip.opacity = minimizing ? 0 : 1
            animations.append((strip, "dissolve", dissolve))
            var bounds: [NSValue] = []
            var positions: [NSValue] = []
            let samples = 36
            for step in 0...samples {
                let t = CGFloat(step) / CGFloat(samples)
                let eased = Self.flightProgress(t)
                let p = minimizing ? eased : 1 - eased
                let rect = Self.stripFrame(index: index, count: count, progress: p, full: full, small: small)
                bounds.append(NSValue(rect: CGRect(origin: .zero, size: rect.size)))
                    positions.append(NSValue(point: CGPoint(x: rect.midX, y: height - rect.midY)))
                if step == samples {
                    strip.bounds = CGRect(origin: .zero, size: rect.size)
                    strip.position = CGPoint(x: rect.midX, y: height - rect.midY)
                }
            }
            for (key, values) in [("bounds", bounds), ("position", positions)] {
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = values
                animation.calculationMode = .linear
                animation.duration = Self.duration
                animations.append((strip, key, animation))
            }
        }
        setPicture(bitmap)
        // Set a shared start after preparing every strip. Preparing the
        // keyframes can take longer than a display frame on a large window.
        let lead: TimeInterval = 1 / 60
        let start = layer.convertTime(CACurrentMediaTime(), from: nil) + lead
        for (host, key, animation) in animations {
            animation.beginTime = start
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            host.add(animation, forKey: key)
        }
        CATransaction.commit()
        // A transaction completion can run immediately if AppKit discarded
        // an unattached layer. The flight owns its lifetime independently.
        DispatchQueue.main.asyncAfter(deadline: .now() + lead + Self.duration) { [weak self, weak canvas] in
            guard let self, let canvas, self.overlay === canvas else { return }
            landed()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak canvas] in
                guard let self, let canvas, self.overlay === canvas else { return }
                self.stop()
            }
        }
        return true
    }

    /// The top of the pane reaches the shelf first. Successive slices follow
    /// along a curved path, so the page bends as it travels rather than scaling
    /// as a rigid card. Reverse the same path when restoring.
    private static func flightProgress(_ time: CGFloat) -> CGFloat {
        let t = min(max(time, 0), 1)
        let tension: CGFloat = 0.85
        if t < 0.5 {
            let x = 2 * t
            return x * x * ((tension + 1) * x - tension) / 2
        }
        let x = 2 * t - 2
        return (x * x * ((tension + 1) * x + tension) + 2) / 2
    }

    private static func stripFrame(index: Int, count: Int, progress p: CGFloat,
                                   full: CGRect, small: CGRect) -> CGRect {
        func edge(_ v: CGFloat) -> (x: CGFloat, y: CGFloat, width: CGFloat) {
            let q = min(1.035, max(-0.035, p + 0.48 * sin(.pi * p) * (1 - 2 * v)))
            return (full.midX + (small.midX - full.midX) * q,
                    full.minY + v * full.height + (small.minY + v * small.height - full.minY - v * full.height) * q,
                    full.width + (small.width - full.width) * q)
        }
        let a = edge(CGFloat(index) / CGFloat(count))
        let b = edge(CGFloat(index + 1) / CGFloat(count))
        let width = (a.width + b.width) / 2
        // Overlap adjacent slices slightly to avoid seams at fractional pixels.
        return CGRect(x: (a.x + b.x - width) / 2, y: a.y,
                      width: width, height: max(0.5, b.y - a.y + 0.75))
    }

    private func setPicture(_ bitmap: CGImage) {
        let count = strips.count
        guard count > 0 else { return }
        for (index, strip) in strips.enumerated() {
            let top = bitmap.height * index / count
            let bottom = bitmap.height * (index + 1) / count
            strip.contents = bitmap.cropping(to: CGRect(x: 0, y: top, width: bitmap.width, height: bottom - top))
        }
        if let preview, preview.bounds.width > 0, preview.bounds.height > 0 {
            let ratio = preview.bounds.width / preview.bounds.height
            let width = min(CGFloat(bitmap.width), CGFloat(bitmap.height) * ratio)
            let height = width / ratio
            let crop = CGRect(x: (CGFloat(bitmap.width) - width) / 2, y: 0,
                              width: width, height: height).integral
            preview.contents = bitmap.cropping(to: crop)
        }
    }
}

private final class PaneFlightCanvas: NSView {
    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension CGRect {
    /// A rectangle in the window's coordinates, which run up, as it is
    /// from the top left of `content`, as SwiftUI's frames are.
    func flippedIn(_ content: NSView) -> CGRect {
        let local = content.convert(self, from: nil)
        return content.isFlipped ? local : CGRect(x: local.minX, y: content.bounds.height - local.maxY, width: width, height: height)
    }
}
