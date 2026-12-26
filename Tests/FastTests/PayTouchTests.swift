import AppKit
import Combine
import LocalAuthenticationEmbeddedUI
import SwiftUI
import Testing
@testable import Fast

/// Touch ID's glyph in the pay sheet (PayTouch).
@MainActor
struct PayTouchTests {
    /// SwiftUI can draw the button while the change is being announced. The
    /// glyph has to be there by then, or the sheet shows the stand-in symbol
    /// and the finger goes unheard until the sheet is made again (#1454).
    @Test func theGlyphIsThereWhenItsChangeIsAnnounced() {
        let touch = PayTouch()
        var seen: [LAAuthenticationView?] = []
        let watch = touch.objectWillChange.sink { seen.append(touch.glyph) }
        defer { watch.cancel(); touch.stop() }

        touch.listen(reason: "test the pay sheet") { _ in }

        #expect(touch.glyph != nil)
        #expect(seen.count == 1)
        #expect(seen.last.flatMap { $0 } === touch.glyph)
    }

    /// macOS cancels a question whose glyph has no size, and pauses one
    /// whose glyph is in no window: it waits until the glyph has both.
    @Test func theFingerIsAskedForOnlyOnceTheGlyphIsDrawn() throws {
        let touch = PayTouch()
        var asked = 0
        touch.question = { _, _, _ in asked += 1 }
        defer { touch.stop() }
        touch.listen(reason: "test the pay sheet") { _ in }
        let glyph = try #require(touch.glyph)
        glyph.translatesAutoresizingMaskIntoConstraints = true

        glyph.frame = NSRect(x: 0, y: 0, width: 16, height: 16)
        touch.shown(glyph)
        #expect(asked == 0, "in no window")

        let window = Self.window()
        window.contentView?.addSubview(glyph)
        glyph.frame = .zero
        touch.shown(glyph)
        #expect(asked == 0, "no size yet")

        glyph.frame = NSRect(x: 0, y: 0, width: 16, height: 16)
        touch.shown(glyph)
        touch.shown(glyph)
        #expect(asked == 1)
    }

    /// The button's own mark, armed the way PayFlow.arm does it: its layout
    /// alone puts the question, once, with the glyph in the window at its size.
    @Test func theMarksLayoutAsksForTheFinger() async throws {
        let touch = PayTouch()
        var asked: [(window: NSWindow?, size: NSSize)] = []
        touch.question = { [unowned touch] _, _, _ in
            asked.append((touch.glyph?.window, touch.glyph?.frame.size ?? .zero))
        }
        defer { touch.stop() }
        let button = Button()
        let window = Self.window()
        let host = NSHostingView(rootView: Face(button: button, touch: touch))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        withAnimation(Motion.arrive) { button.armed = true }
        touch.listen(reason: "test the pay sheet") { _ in }

        #expect(try await Loaded.until(5) { host.layoutSubtreeIfNeeded(); return !asked.isEmpty })
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        #expect(asked.count == 1)
        #expect(asked.first?.window === window)
        #expect(asked.first?.size == NSSize(width: 16, height: 16))
    }

    private final class Button: ObservableObject {
        @Published var armed = false
    }

    private struct Face: View {
        @ObservedObject var button: Button
        let touch: PayTouch

        var body: some View {
            ZStack {
                if button.armed { PayTouchMark(touch: touch, live: true) }
            }
            .frame(width: 40, height: 40)
        }
    }

    private static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }
}
