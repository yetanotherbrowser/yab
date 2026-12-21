import AppKit
import Testing
@testable import Fast

/// Regression coverage for interactive folder preview hover stability:
/// diagonal aim corridors, EdgeHandle event forwarding, cold-window mouse
/// tracking, root preview hover keep-alive, deterministic initial placement,
/// and floating sidebar (`Brim`) retention across intervening rows.
@MainActor @Suite(.serialized)
struct FolderHoverTransferTests {
    private final class Pointer {
        var spot = CGPoint.zero
    }

    /// Borderless test window that reports key status deterministically without
    /// requiring window-server activation in headless or background test runs.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// Top-left flipped content view matching SwiftUI hosting views used by `KeySky`.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private struct World {
        let browser: Browser
        let glance: TabGlance
        let folderA: Nest
        let folderB: Nest
        let extraTab: Tab
        let pointer: Pointer
    }

    private func withWorld(
        axis: GlanceAim.Axis = .horizontal,
        body: (World) async throws -> Void
    ) async rethrows {
        _ = NSApplication.shared
        let id = UUID()
        let browser = Browser(windowID: id)

        let folderA = Nest(name: "Metrics", open: false)
        let folderB = Nest(name: "Operations", open: false)
        var createdTabs: [Tab] = []

        for index in 0..<6 {
            let tab = Tab()
            tab.restore(url: URL(string: "https://metrics-\(index).test/")!, title: "Metric \(index)")
            tab.kept = true
            tab.nest = folderA
            browser.prepare(tab)
            createdTabs.append(tab)
        }
        for index in 0..<2 {
            let tab = Tab()
            tab.restore(url: URL(string: "https://ops-\(index).test/")!, title: "Ops \(index)")
            tab.kept = true
            tab.nest = folderB
            browser.prepare(tab)
            createdTabs.append(tab)
        }
        let extraTab = Tab()
        extraTab.restore(url: URL(string: "https://ordinary.test/")!, title: "Ordinary Tab")
        browser.prepare(extraTab)
        createdTabs.append(extraTab)

        browser.lay(createdTabs)
        browser.activeID = nil
        browser.takeOwnFolders()
        browser.folderBook.refresh()

        let glance = browser.glance
        let pointer = Pointer()
        glance.pointerLocation = { pointer.spot }
        glance.aimAxisOverride = axis

        defer {
            glance.drop()
            glance.pointerLocation = nil
            glance.aimAxisOverride = nil
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in createdTabs { tab.close() }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }

        try await body(World(
            browser: browser,
            glance: glance,
            folderA: folderA,
            folderB: folderB,
            extraTab: extraTab,
            pointer: pointer
        ))
    }

    @Test func glanceAimHorizontalAndVerticalGeometry() {
        let rightPreview = CGRect(x: 224, y: 54, width: 350, height: 315)
        // Left sidebar moving diagonally down-right toward the preview's left edge.
        #expect(GlanceAim.contains(
            origin: CGPoint(x: 70, y: 78),
            point: CGPoint(x: 115, y: 118),
            preview: rightPreview,
            axis: .horizontal
        ))
        // Straight vertical motion makes zero forward progress and exits the corridor.
        #expect(!GlanceAim.contains(
            origin: CGPoint(x: 115, y: 118),
            point: CGPoint(x: 115, y: 132),
            preview: rightPreview,
            axis: .horizontal
        ))
        // Points past the near edge (inside the preview) are outside the pre-entry corridor.
        #expect(!GlanceAim.contains(
            origin: CGPoint(x: 70, y: 78),
            point: CGPoint(x: 240, y: 120),
            preview: rightPreview,
            axis: .horizontal
        ))
        // Origins already inside the preview's horizontal span never form an aim corridor.
        #expect(!GlanceAim.contains(
            origin: CGPoint(x: 280, y: 100),
            point: CGPoint(x: 240, y: 100),
            preview: rightPreview,
            axis: .horizontal
        ))

        let leftPreview = CGRect(x: 126, y: 54, width: 350, height: 315)
        // Right sidebar moving diagonally down-left toward the preview's right edge.
        #expect(GlanceAim.contains(
            origin: CGPoint(x: 620, y: 78),
            point: CGPoint(x: 560, y: 125),
            preview: leftPreview,
            axis: .horizontal
        ))
        #expect(!GlanceAim.contains(
            origin: CGPoint(x: 560, y: 125),
            point: CGPoint(x: 590, y: 125),
            preview: leftPreview,
            axis: .horizontal
        ))

        let belowPreview = CGRect(x: 20, y: 48, width: 350, height: 260)
        // Top tab strip moving diagonally down-right toward the preview's top edge.
        #expect(GlanceAim.contains(
            origin: CGPoint(x: 60, y: 24),
            point: CGPoint(x: 140, y: 36),
            preview: belowPreview,
            axis: .vertical
        ))
        // Pure lateral motion across top-strip folders exits the vertical corridor.
        #expect(!GlanceAim.contains(
            origin: CGPoint(x: 140, y: 36),
            point: CGPoint(x: 170, y: 36),
            preview: belowPreview,
            axis: .vertical
        ))
    }

    @Test func leftSidebarDiagonalTravelAcrossAdjacentFolderHoldsPreview() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Cross the adjacent collapsed folder diagonally toward a lower row in the preview.
            world.pointer.spot = CGPoint(x: 115, y: 118)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)

            // Enter the preview panel and verify it stays open past the corridor duration.
            world.pointer.spot = CGPoint(x: 260, y: 240)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)
        }
    }

    @Test func leavingFolderVerticallyIntoGapBeforeTurningDiagonallyHoldsPreview() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Step straight down off folderA into the 5pt gap between rows.
            // No grace window has started yet, so this step leaves grace available.
            world.pointer.spot = CGPoint(x: 70, y: 98)
            world.glance.moved(to: world.pointer.spot)
            #expect(world.glance.shownFolder == world.folderA.key)

            // Turn diagonally across folderB toward the preview list.
            world.pointer.spot = CGPoint(x: 115, y: 118)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)

            // Reach the preview panel and verify it stays open.
            world.pointer.spot = CGPoint(x: 260, y: 220)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)
        }
    }

    @Test func leftSidebarDiagonalTravelAcrossOrdinaryTabHoldsPreview() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameTab = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.browser.keySky.lay(world.extraTab.id, frameTab)

            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Cross an ordinary tab row below the folder diagonally toward the preview.
            world.pointer.spot = CGPoint(x: 135, y: 118)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hover(world.extraTab.id, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.shown == nil)
            #expect(world.glance.searching)

            // Enter the preview panel and confirm the folder preview stays up.
            world.pointer.spot = CGPoint(x: 260, y: 220)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)
        }
    }

    @Test func leftSidebarTurningVerticallyOntoAdjacentFolderTransfersPromptly() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Enter the adjacent folder diagonally so the corridor initially holds folderA.
            world.pointer.spot = CGPoint(x: 110, y: 112)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            #expect(world.glance.shownFolder == world.folderA.key)

            // Turn straight downward inside folderB to abandon travel toward the preview.
            world.pointer.spot = CGPoint(x: 110, y: 126)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(160))
            #expect(world.glance.shownFolder == world.folderB.key)
            #expect(world.glance.searching)
        }
    }

    @Test func rightSidebarDiagonalTravelHoldsPreviewThenTransfersOnTurn() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 480, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 480, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 126, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 620, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Diagonal travel down-left across folderB holds folderA's preview.
            world.pointer.spot = CGPoint(x: 565, y: 116)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)

            // Turning straight down cancels the aim corridor and transfers to folderB.
            world.pointer.spot = CGPoint(x: 565, y: 128)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(160))
            #expect(world.glance.shownFolder == world.folderB.key)
        }
    }

    @Test func topStripVerticalDiagonalTravelHoldsPreviewThenTransfersLaterally() async throws {
        try await withWorld(axis: .vertical) { world in
            let frameA = CGRect(x: 20, y: 10, width: 100, height: 32)
            let frameB = CGRect(x: 126, y: 10, width: 100, height: 32)
            let preview = CGRect(x: 20, y: 48, width: 350, height: 260)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 60, y: 24)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Diagonal travel down-right across folderB toward the preview below.
            world.pointer.spot = CGPoint(x: 140, y: 36)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)

            // Pure horizontal movement along the top strip exits the vertical corridor.
            world.pointer.spot = CGPoint(x: 175, y: 36)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(160))
            #expect(world.glance.shownFolder == world.folderB.key)
        }
    }

    @Test func boundedAimDeadlineCannotBeExtendedIndefinitely() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 40, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Enter folderB diagonally to arm the bounded aim deadline.
            world.pointer.spot = CGPoint(x: 65, y: 110)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            #expect(world.glance.shownFolder == world.folderA.key)

            // Repeated small forward moves inside folderB must not push the deadline out forever.
            for step in 1...6 {
                try await Task.sleep(for: .milliseconds(65))
                world.pointer.spot = CGPoint(x: 65 + CGFloat(step) * 3, y: 110 + CGFloat(step) * 2)
                world.glance.moved(to: world.pointer.spot)
            }
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderB.key)
        }
    }

    @Test func continuingBriskMotionPastExpirySwitchesAfterSettleWithoutRestartingGrace() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameB = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.folderFrames[world.folderB.key] = frameB

            world.pointer.spot = CGPoint(x: 25, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            // Enter folderB diagonally to arm the single 0.35s grace deadline.
            world.pointer.spot = CGPoint(x: 45, y: 108)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hoverFolder(world.folderB.key, true)
            #expect(world.glance.shownFolder == world.folderA.key)

            // Keep moving briskly (> 90 pt/s) forward across folderB past the
            // initial 0.35s expiry so `readyFolder` waits on `settle` while
            // post-expiry forward moves still arrive.
            for step in 1...10 {
                try await Task.sleep(for: .milliseconds(50))
                world.pointer.spot = CGPoint(x: 45 + CGFloat(step) * 10, y: 108 + CGFloat(step) * 2)
                world.glance.moved(to: world.pointer.spot)
            }

            // Once the pointer stops, switching completes within the 0.08s settle
            // interval with no restarted 0.35s grace window.
            try await Task.sleep(for: .milliseconds(160))
            #expect(world.glance.shownFolder == world.folderB.key)
            #expect(world.glance.searching)
        }
    }

    @Test func leavingPreviewDismissesCleanly() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)

            world.glance.folderFrames[world.folderA.key] = frameA
            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)

            world.pointer.spot = CGPoint(x: 280, y: 180)
            world.glance.moved(to: world.pointer.spot)
            #expect(world.glance.shownFolder == world.folderA.key)

            world.pointer.spot = CGPoint(x: 720, y: 450)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == nil)
            #expect(!world.glance.taking)
            #expect(world.glance.previewFrame == nil)
        }
    }

    @Test func edgeHandleForwardsMouseMovedBeforeSwallowingAndTabGlanceDeduplicates() async throws {
        try await withWorld(axis: .horizontal) { world in
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
            window.contentView = content
            let handle = EdgeHandle.Handle(frame: NSRect(x: 218, y: 0, width: 20, height: 600))
            content.addSubview(handle)
            defer {
                handle.stopWatching()
                window.orderOut(nil)
            }

            world.browser.keySky.groundView = content
            world.glance.pointerLocation = nil

            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            // Preview overlaps the right edge of the resize strip (x: 224...574).
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)
            world.glance.folderFrames[world.folderA.key] = frameA
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.hoverFolder(world.folderA.key, false)

            var forwarded = 0
            handle.observeMoved = { event in
                forwarded += 1
                world.glance.observeMouseMoved(event)
            }

            // AppKit window coordinates have y = 0 at the bottom; in a 600pt-tall
            // flipped contentView, window y = 480 maps to top-left y = 120 inside preview.
            let event = try #require(NSEvent.mouseEvent(
                with: .mouseMoved,
                location: NSPoint(x: 226, y: 480),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 0,
                pressure: 0
            ))

            // EdgeHandle still swallows the event to keep resize cursor ownership,
            // while forwarding it to TabGlance so entering the preview cancels dismissal.
            #expect(handle.moved(event) == nil)
            #expect(forwarded == 1)

            // Delivering the exact same event again (as when TabGlance's monitor ran first)
            // is deduplicated cleanly without disturbing preview state.
            world.glance.observeMouseMoved(event)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(world.glance.searching)
        }
    }

    @Test func openingFolderPreviewEnablesColdWindowMouseMovedEvents() async {
        await withWorld(axis: .horizontal) { world in
            let window = KeyWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
            window.contentView = content
            window.acceptsMouseMovedEvents = false
            world.browser.keySky.groundView = content
            defer { window.orderOut(nil) }

            world.glance.folderFrames[world.folderA.key] = CGRect(x: 8, y: 60, width: 212, height: 36)
            world.glance.pretendFolder(world.folderA.key, true)
            #expect(window.acceptsMouseMovedEvents)
        }
    }

    @Test func previewHoverHoldsPreviewAndIgnoresSpuriousExitInsideFrame() async throws {
        try await withWorld(axis: .horizontal) { world in
            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)
            world.glance.folderFrames[world.folderA.key] = frameA
            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview

            // Simulate leaving the folder in a cold window with no `.mouseMoved` delivery,
            // relying on the root preview's `.onHover(true)` to keep the panel open.
            world.pointer.spot = CGPoint(x: 280, y: 150)
            world.glance.hoverFolder(world.folderA.key, false)
            world.glance.previewHover(true)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)

            // A spurious `.onHover(false)` while the pointer is still inside `previewFrame`
            // must not dismiss the panel.
            world.glance.previewHover(false)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == world.folderA.key)

            // Once the pointer is outside `previewFrame`, `.onHover(false)` starts dismissal.
            world.pointer.spot = CGPoint(x: 720, y: 450)
            world.glance.previewHover(false)
            try await Task.sleep(for: .milliseconds(420))
            #expect(world.glance.shownFolder == nil)
        }
    }

    @Test func folderPreviewDeterministicInitialHeightMatchesFirstFramePlacement() {
        let window = CGSize(width: 1200, height: 700)
        let bottomFolder = CGRect(x: 8, y: 620, width: 212, height: 36)
        let expectedHeight = FolderPreview.height(6, foot: false)

        // With deterministic height, the first-frame origin lands directly on
        // its final upward-opening y coordinate without waiting for measurement.
        let firstFrame = GlanceLayer.previewOrigin(
            for: bottomFolder,
            in: window,
            height: expectedHeight,
            side: true,
            onRight: false,
            falls: false
        )
        let staleZeroHeight = GlanceLayer.previewOrigin(
            for: bottomFolder,
            in: window,
            height: 0,
            side: true,
            onRight: false,
            falls: false
        )
        #expect(firstFrame.x == bottomFolder.maxX + 4)
        #expect(firstFrame.y == bottomFolder.midY + FolderPreview.field / 2 - expectedHeight)
        #expect(firstFrame.y != staleZeroHeight.y)
    }

    @Test func brimAutoHideSidebarStaysHeldAcrossDiagonalCorridorAndReleasesOnDismiss() async throws {
        try await withWorld(axis: .horizontal) { world in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.borderless],
                backing: .buffered,
                defer: true
            )
            Brim.keep(window, for: world.browser)

            let frameA = CGRect(x: 8, y: 60, width: 212, height: 36)
            let frameTab = CGRect(x: 8, y: 101, width: 212, height: 36)
            let preview = CGRect(x: 224, y: 54, width: 350, height: 315)
            world.glance.folderFrames[world.folderA.key] = frameA
            world.browser.keySky.lay(world.extraTab.id, frameTab)

            world.pointer.spot = CGPoint(x: 70, y: 78)
            world.glance.pretendFolder(world.folderA.key, true)
            world.glance.previewFrame = preview
            world.glance.moved(to: world.pointer.spot)
            #expect(Brim.benchColumnHeld(in: window, world.browser) == "card")

            // Crossing an ordinary tab diagonally must not drop `taking` and release the sidebar.
            world.pointer.spot = CGPoint(x: 135, y: 118)
            world.glance.moved(to: world.pointer.spot)
            world.glance.hover(world.extraTab.id, true)
            try await Task.sleep(for: .milliseconds(120))
            #expect(world.glance.shownFolder == world.folderA.key)
            #expect(Brim.benchColumnHeld(in: window, world.browser) == "card")

            // Moving out of the preview releases the sidebar after dismissal.
            world.pointer.spot = CGPoint(x: 720, y: 450)
            world.glance.moved(to: world.pointer.spot)
            try await Task.sleep(for: .milliseconds(420))
            #expect(Brim.benchColumnHeld(in: window, world.browser).isEmpty)
        }
    }
}
