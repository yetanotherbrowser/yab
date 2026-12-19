import SwiftUI
import AppKit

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

    final class Handle: NSView {
        var tab: Tab?
        weak var browser: Browser?
        private var down: CGPoint?
        private var carrying = false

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

