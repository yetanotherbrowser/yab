import AppKit
import SwiftUI
import Testing
@testable import Fast

/// A new window with no page, the column put away and the window edge to
/// edge: its top moves the window, as a page's does, and the field standing
/// in it keeps its own clicks (#1216).
@MainActor
@Suite(.serialized)
struct EmptyWindowDragTests {
    @MainActor
    private final class Fixture {
        let id = UUID()
        let browser: Browser
        let window: NSWindow
        let host: NSHostingView<ContentView>

        init(width: CGFloat = 1000, height: CGFloat) throws {
            try #require(Store.testing && Store.unitTests && Store.settings !== UserDefaults.standard)
            _ = NSApplication.shared
            browser = Browser(windowID: id)
            browser.prefs.sidebar = true
            browser.prefs.sideShut = true
            browser.prefs.backdrop = .none
            host = NSHostingView(rootView: ContentView(browser: browser))
            window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            BrowserWindows.shared.register(window, for: browser)
            window.contentView = host
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
        }

        /// What a press this far in from the window's top left lands on.
        func hit(x: CGFloat, down: CGFloat) -> NSView? {
            let point = NSPoint(x: x, y: host.isFlipped ? down : host.bounds.height - down)
            return window.contentView?.superview?.hitTest(host.convert(point, to: nil))
        }

        func close() {
            window.contentView = nil
            window.close()
            BrowserWindows.shared.forgetForTests(browser)
            browser.letGo()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            browser.dropSpare()
            for suffix in Set([""] + browser.spaces.map({ "-" + $0.id.uuidString })) {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString)\(suffix).json"))
            }
            try? FileManager.default.removeItem(at: Store.file("spaces-window-\(id.uuidString).json"))
        }
    }

    @Test func theTopOfAnEmptyWindowMovesIt() throws {
        let fixture = try Fixture(height: 700)
        defer { fixture.close() }
        try #require(fixture.browser.active == nil && fixture.browser.fieldShowing)
        let middle = fixture.host.bounds.midX
        for down: CGFloat in [4, 30, TopDragRelay.band - 4] {
            #expect(fixture.hit(x: middle, down: down) is WindowHandle, "\(down) points down")
        }
        #expect(!(fixture.hit(x: middle, down: TopDragRelay.band + 20) is WindowHandle))
    }

    @Test func theFieldKeepsItsClicksWhereItRisesIntoTheTop() throws {
        let fixture = try Fixture(height: 480)
        defer { fixture.close() }
        try #require(fixture.browser.active == nil && fixture.browser.fieldShowing)
        let field = Omnibox.top(in: fixture.host.bounds.height)
        try #require(field + 10 < TopDragRelay.band, "the field must stand in the band for this check")
        #expect(!(fixture.hit(x: fixture.host.bounds.midX, down: field + 10) is WindowHandle))
        let beside = (fixture.host.bounds.width - Metrics.fieldWidth) / 4
        #expect(fixture.hit(x: fixture.host.bounds.width - beside, down: field + 10) is WindowHandle)
    }
}
