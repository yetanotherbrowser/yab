import AppKit
import Testing
@testable import Fast

@MainActor
struct ChromiumFullscreenPlaceholderTests {
    @Test func aClickOnThePlaceholderGivesTheScreenBack() throws {
        var exits = 0
        let stand = ChromiumFullscreenPlaceholder(frame: NSRect(x: 0, y: 0, width: 400, height: 300)) { exits += 1 }
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 200, y: 150),
                                                     modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        stand.mouseDown(with: click)
        #expect(exits == 1)
        // The browser window may be behind: its first click still counts.
        #expect(stand.acceptsFirstMouse(for: click))
    }

    @Test func voiceOverCanPressItToo() {
        var exits = 0
        let stand = ChromiumFullscreenPlaceholder(frame: NSRect(x: 0, y: 0, width: 400, height: 300)) { exits += 1 }
        #expect(stand.accessibilityRole() == .button)
        #expect(stand.accessibilityLabel() == ChromiumFullscreenPlaceholder.words)
        #expect(stand.accessibilityPerformPress())
        #expect(exits == 1)
    }

    @Test func itFollowsTheStageWhenTheWindowIsResized() {
        let stand = ChromiumFullscreenPlaceholder(frame: NSRect(x: 0, y: 0, width: 400, height: 300)) {}
        #expect(stand.autoresizingMask.contains([.width, .height]))
    }
}
