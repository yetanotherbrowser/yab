import SwiftUI
import AppKit

/// Tab drags can move across native views, including web views that set their
/// own cursor. Reassert the hand after each drag event until the drag ends.
@MainActor enum TabDragCursor {
    private static var owners: Set<UUID> = []
    private static var monitor: Any?

    static func begin(_ owner: UUID) {
        owners.insert(owner)
        NSCursor.closedHand.set()
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { event in
            if event.type == .leftMouseDragged {
                DispatchQueue.main.async { if !owners.isEmpty { NSCursor.closedHand.set() } }
            } else {
                DispatchQueue.main.async { finishAll() }
            }
            return event
        }
    }

    static func end(_ owner: UUID) {
        owners.remove(owner)
        if owners.isEmpty { finishAll() }
    }

    private static func finishAll() {
        guard monitor != nil else { return }
        owners.removeAll()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NSCursor.arrow.set()
        if let window = NSApp.keyWindow, let content = window.contentView {
            window.invalidateCursorRects(for: content)
        }
    }
}

struct TabDragCursorWhile: ViewModifier {
    let dragging: Bool
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        content
            .onChange(of: dragging) { _, active in
                if active { TabDragCursor.begin(owner) } else { TabDragCursor.end(owner) }
            }
            .onDisappear { TabDragCursor.end(owner) }
    }
}

/// The four-dot grip at the start of each split band.
struct SplitGrip: View {
    var body: some View {
        VStack(spacing: 4) {
            ForEach(0..<2) { _ in
                HStack(spacing: 4) {
                    Circle()
                    Circle()
                }
            }
        }
        .foregroundStyle(Palette.ink.opacity(0.55))
        .frame(width: 7, height: 7)
        .frame(width: 20, height: 24)
        .accessibilityHidden(true)
    }
}

/// AppKit tracking for split grips and parked cards, including hosted views
/// that reset the cursor after the mouse event has been dispatched.
class SplitHandView: NSView {
    var handArea: NSRect { bounds }
    private var handTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        if let handTracking { removeTrackingArea(handTracking) }
        let tracking = NSTrackingArea(rect: handArea, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner: self)
        addTrackingArea(tracking)
        handTracking = tracking
        super.updateTrackingAreas()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed, window != nil { updateTrackingAreas() }
    }

    private func hand() -> NSCursor { SplitDeck.shared.active ? .closedHand : .openHand }
    override func resetCursorRects() { addCursorRect(handArea, cursor: hand()) }
    override func mouseEntered(with event: NSEvent) { showHand() }
    override func mouseMoved(with event: NSEvent) { showHand() }
    override func mouseExited(with event: NSEvent) {
        if !SplitDeck.shared.active, NSCursor.current === NSCursor.openHand { NSCursor.arrow.set() }
    }

    private func showHand() {
        hand().set()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isKeyWindow else { return }
            let point = self.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard self.visibleRect.contains(point), self.handArea.contains(point) else { return }
            self.hand().set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        CursorUpdateGuard.run(self) {
            if SplitDeck.shared.active || handArea.contains(convert(event.locationInWindow, from: nil)) { hand().set() }
            else { super.cursorUpdate(with: event) }
        }
    }
}

/// An AppKit hit target for native hosted bands. SwiftUI's gesture on a
/// surrounding stack can lose the drag to the editor's WebKit responder.
struct SplitBandHandle: NSViewRepresentable {
    let tab: Tab
    let browser: Browser

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.tab = tab
        view.browser = browser
        return view
    }

    func updateNSView(_ view: Handle, context: Context) {
        view.tab = tab
        view.browser = browser
    }

    final class Handle: SplitHandView {
        var tab: Tab?
        weak var browser: Browser?
        private var down: CGPoint?
        private var carrying = false
        override var handArea: NSRect {
            NSRect(x: bounds.minX, y: bounds.minY, width: min(20, bounds.width), height: bounds.height)
        }

        override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let down, let tab, let browser else { return }
            let p = event.locationInWindow
            if !carrying, hypot(p.x - down.x, p.y - down.y) >= 6 {
                carrying = SplitDeck.shared.begin(tab, in: browser)
            }
            if carrying { SplitDeck.shared.move() }
        }

        override func mouseUp(with event: NSEvent) {
            if carrying, let tab, let browser, let drop = SplitDeck.shared.end() {
                browser.dropSplit(tab, drop)
            }
            carrying = false
            down = nil
        }
    }
}

/// The shelf uses the same deck as the split bands. A click restores in
/// place; crossing the drag threshold carries the preview instead.
struct SplitShelfHandle: NSViewRepresentable {
    let tab: Tab
    let browser: Browser

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.tab = tab
        view.browser = browser
        return view
    }

    func updateNSView(_ view: Handle, context: Context) {
        view.tab = tab
        view.browser = browser
    }

    final class Handle: SplitHandView {
        var tab: Tab?
        weak var browser: Browser?
        private var down: CGPoint?
        private var tried = false
        private var carrying = false

        override func mouseDown(with event: NSEvent) {
            down = event.locationInWindow
            tried = false
            carrying = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, let tab, let browser else { return }
            let point = event.locationInWindow
            if !tried, hypot(point.x - down.x, point.y - down.y) >= 6 {
                tried = true
                if let content = window?.contentView {
                    let rect = content.convert(bounds, from: self)
                    let home = CGRect(x: rect.minX - content.bounds.minX,
                                      y: content.isFlipped ? rect.minY - content.bounds.minY : content.bounds.maxY - rect.maxY,
                                      width: rect.width, height: rect.height)
                    carrying = SplitDeck.shared.begin(tab, in: browser, home: home)
                }
            }
            if carrying { SplitDeck.shared.move() }
        }

        override func mouseUp(with event: NSEvent) {
            defer { down = nil; tried = false; carrying = false }
            guard let tab, let browser else { return }
            if carrying {
                if let drop = SplitDeck.shared.end() { browser.dropSplit(tab, drop) }
            } else if !tried, bounds.contains(convert(event.locationInWindow, from: nil)) {
                browser.restorePane(tab.id)
            }
        }
    }
}

/// The band of either kind of split tab carries through the same deck.
struct SplitBandCarry: ViewModifier {
    let tab: Tab?
    let browser: Browser?
    @State private var tried = false
    @State private var carrying = false

    func body(content: Content) -> some View {
        if let tab, let browser {
            content.gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { value in
                        if !tried {
                            tried = true
                            let start = value.startLocation
                            carrying = SplitDeck.shared.begin(tab, in: browser, at: start,
                                home: CGRect(x: start.x - 90, y: start.y - 14, width: 180, height: 28))
                        }
                        if carrying { SplitDeck.shared.move(to: value.location) }
                    }
                    .onEnded { _ in
                        if carrying, let drop = SplitDeck.shared.end() { browser.dropSplit(tab, drop) }
                        carrying = false
                        tried = false
                    }
            )
        } else {
            content
        }
    }
}

