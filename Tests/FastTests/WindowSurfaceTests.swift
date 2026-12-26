import AppKit
import Testing
@testable import Fast

struct WindowSurfaceTests {
    @Test func opaqueLooksDoNotNeedASeeThroughWindow() {
        #expect(!WindowSurface.seeThrough(glass: .off, transparency: 0, reduced: false,
                                          overOpacity: 1, cover: 0, covering: false))
        #expect(!WindowSurface.seeThrough(glass: .opaque, transparency: 0, reduced: true,
                                          overOpacity: 0, cover: 0, covering: false))
        // Reduce Transparency draws the coating whole, so the window can sit opaque.
        #expect(!WindowSurface.seeThrough(glass: .off, transparency: 1, reduced: true,
                                          overOpacity: 1, cover: 0, covering: false))
    }

    @Test func glassAndTransparencyKeepTheWindowSeeThrough() {
        #expect(WindowSurface.seeThrough(glass: .clear, transparency: 0.6, reduced: false,
                                         overOpacity: 1, cover: 0, covering: false))
        #expect(WindowSurface.seeThrough(glass: .regular, transparency: 0.8, reduced: false,
                                         overOpacity: 1, cover: 0, covering: false))
        #expect(WindowSurface.seeThrough(glass: .off, transparency: 0.4, reduced: false,
                                         overOpacity: 1, cover: 0, covering: false))
        // A see-through space coming over an opaque one.
        #expect(WindowSurface.seeThrough(glass: .off, transparency: 0, reduced: false,
                                         overOpacity: 0.4, cover: 0.5, covering: false))
        #expect(WindowSurface.seeThrough(glass: .off, transparency: 0, reduced: false,
                                         overOpacity: 0.4, cover: 0, covering: true))
    }

    @MainActor @Test func dressingAWindowStartsItOpaque() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        WindowSurface.opaque(window)
        #expect(window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 1)
    }

    @MainActor @Test func backdropFollowsTransparencyOnTheWindow() throws {
        _ = NSApplication.shared
        let view = WindowBackdropView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        let color = try #require(NSColor(hex: "8DB6E6"))
        view.wear(SpaceWash.Paint(color: color, grain: 0, transparency: 0))
        #expect(window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 1)

        view.wear(SpaceWash.Paint(color: color, grain: 0, transparency: 1))
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduced {
            #expect(window.isOpaque)
            #expect(window.backgroundColor.alphaComponent == 1)
        } else {
            #expect(!window.isOpaque)
            #expect(window.backgroundColor.alphaComponent == 0)
        }

        view.wear(SpaceWash.Paint(color: color, grain: 0, transparency: 0))
        #expect(window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 1)

        window.contentView = nil
        #expect(window.isOpaque)
    }

    @MainActor @Test func liquidGlassKeepsTheWindowSeeThrough() throws {
        guard #available(macOS 26.0, *) else { return }
        guard WindowGlassPolicy.current(enabled: true, dark: false) == .regular else { return }
        _ = NSApplication.shared
        let view = WindowBackdropView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let milk = NSColor(white: 0.92, alpha: 1)
        view.wear(SpaceWash.Paint(color: milk, grain: 0,
                                 transparency: WindowGlassPolicy.transparency(for: milk), glass: true))
        #expect(view.glassStyle == .regular)
        #expect(!window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 0)

        view.wear(SpaceWash.Paint(color: milk, grain: 0, transparency: 0, glass: false))
        #expect(view.glassStyle == .off)
        #expect(window.isOpaque)
        window.contentView = nil
    }
}
