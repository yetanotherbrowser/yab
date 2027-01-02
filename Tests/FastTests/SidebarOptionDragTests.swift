import AppKit
import Testing
import WebKit
@testable import Fast

/// Exercise the local event monitor and native column, not just a modifier predicate.
@MainActor
@Suite(.serialized)
struct SidebarOptionDragTests {
    private final class Surface: NSView {
        override func mouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {}
    }

    private func withColumn(_ check: (Browser, ColumnPage, NSWindow, [Tab]) throws -> Void) throws {
        try #require(Store.testing && Store.world != nil)
        _ = NSApplication.shared
        let browser = Browser(windowID: UUID())
        browser.lookForMailSignInLink = {}
        browser.dropSpare()
        let prefs = browser.prefs
        let old = (prefs.sidebar, prefs.sideShut, prefs.sideWidth, prefs.usesSpaces)
        prefs.sidebar = true; prefs.sideShut = false; prefs.sideWidth = 240; prefs.usesSpaces = false
        let tabs = (0..<3).map { n -> Tab in
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let tab = Tab(configuration: config)
            tab.restore(url: URL(string: "https://option-drag.invalid/\(n)")!, title: "Tab \(n)")
            browser.prepare(tab)
            return tab
        }
        browser.lay(tabs)
        browser.activeID = tabs[0].id
        browser.takeOwnFolders()
        let window = NSWindow(contentRect: CGRect(x: -30000, y: 0, width: 240, height: 650),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pages = ColumnPages(browser: browser)
        window.contentView = pages
        pages.frame = CGRect(x: 0, y: 0, width: 240, height: 650)
        pages.given(.init(lead: ColumnLayout.lead(browser, pins: browser.pinCellCount), footRoom: 0, top: 36, foot: false),
                    look: .init(tone: nil, scheme: .light, titleSize: 13, grain: 0))
        pages.sync()
        let page = try #require(pages.shown)
        let surface = Surface(frame: page.bounds)
        page.addSubview(surface, positioned: .above, relativeTo: nil)
        defer {
            page.hand.grip.watch(false)
            pages.stop()
            window.close()
            browser.letGoArranging()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            browser.tabs.forEach { $0.close() }
            browser.dropSpare()
            prefs.sidebar = old.0; prefs.sideShut = old.1; prefs.sideWidth = old.2; prefs.usesSpaces = old.3
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
                Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            }
        }
        try check(browser, page, window, tabs)
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, flags: NSEvent.ModifierFlags,
                       page: ColumnPage, window: NSWindow) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: page.convert(point, to: nil),
            modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        NSApp.sendEvent(event)
    }

    @Test func optionClickStillReachesTheSplitAction() throws {
        try withColumn { browser, page, window, tabs in
            let y = try #require(page.rowMiddle(tabs[1].id.uuidString))
            let point = CGPoint(x: 120, y: y)
            try mouse(.leftMouseDown, at: point, flags: .option, page: page, window: window)
            try mouse(.leftMouseUp, at: point, flags: .option, page: page, window: window)
            #expect(Browser.rowClick(.option, groups: browser.prefs.optShiftFolders) == .split)
            #expect(browser.tabs.count == 3)
        }
    }

    @Test func optionDragKeepsOriginalAndPlacesOneCopy() throws {
        try withColumn { browser, page, window, tabs in
            let y = try #require(page.rowMiddle(tabs[0].id.uuidString))
            let start = CGPoint(x: 120, y: y)
            let end = CGPoint(x: 120, y: y + ColumnLayout.step * 1.6)
            try mouse(.leftMouseDown, at: start, flags: .option, page: page, window: window)
            try mouse(.leftMouseDragged, at: end, flags: .option, page: page, window: window)
            let copy = try #require(browser.tabs.first { candidate in
                !tabs.contains(where: { $0 === candidate }) && candidate.id == page.hand.dragging
            })
            #expect(copy !== tabs[0] && copy.address == tabs[0].address)
            #expect(browser.activeID == tabs[0].id)
            try mouse(.leftMouseUp, at: end, flags: .option, page: page, window: window)
            #expect(browser.tabs.count == 4)
            #expect(browser.tabs.contains { $0 === tabs[0] } && browser.tabs.contains { $0 === copy })
            #expect(browser.activeID == copy.id)
            #expect(browser.tabs.map(\.id) == [tabs[0], tabs[1], copy, tabs[2]].map(\.id))
        }
    }

    @Test func keptDragCopyCanEnterSplitWithoutBeingCopiedAgain() throws {
        try withColumn { browser, page, window, tabs in
            tabs[0].kept = true
            page.refresh(nil)
            let y = try #require(page.rowMiddle(tabs[0].id.uuidString))
            let start = CGPoint(x: 120, y: y)
            let end = CGPoint(x: 120, y: y + 12)
            try mouse(.leftMouseDown, at: start, flags: .option, page: page, window: window)
            try mouse(.leftMouseDragged, at: end, flags: .option, page: page, window: window)
            let copy = try #require(browser.tabs.first { $0.id == page.hand.dragging })
            #expect(copy.kept)
            page.hand.prepareCopyForSplit(copy)
            #expect(!Browser.stays(copy))
            browser.splitBook.place = CGRect(x: 0, y: 0, width: 1200, height: 800)
            browser.split(copy, with: tabs[1])
            #expect(browser.tabs.count == 4 && browser.pair(of: copy.id)?.contains(tabs[1].id) == true)
            #expect(tabs[0].kept)
            page.hand.breakSpaceCarry()
        }
    }

    @Test func escapeReturnsHomeBeforeDiscardingCopy() throws {
        try withColumn { browser, page, window, tabs in
            let home = browser.spaceID
            let away = Space(id: UUID(), name: "Option drag test", icon: "🧪", ownSignIns: false)
            let saved = Store.settings.object(forKey: "spaces")
            browser.prefs.usesSpaces = true
            browser.spaces.append(away)
            Spaces.sharing.insert(away.id)
            browser.parked[away.id] = Parked(tabs: [], active: nil)
            defer {
                if browser.spaceID != home { browser.switchSpace(to: home) }
                Spaces.sharing.remove(away.id)
                Spaces.pageCounts[away.id] = nil
                Store.settings.set(saved, forKey: "spaces")
            }
            let y = try #require(page.rowMiddle(tabs[0].id.uuidString))
            let start = CGPoint(x: 120, y: y)
            try mouse(.leftMouseDown, at: start, flags: .option, page: page, window: window)
            try mouse(.leftMouseDragged, at: CGPoint(x: 120, y: y + 12), flags: .option, page: page, window: window)
            let copyID = try #require(page.hand.dragging)
            browser.switchSpace(to: away.id)
            #expect(browser.spaceID == away.id)
            page.hand.breakSpaceCarry()
            #expect(browser.spaceID == home)
            #expect(browser.tabs.map(\.id) == tabs.map(\.id) && !browser.tabs.contains { $0.id == copyID })
        }
    }

    @Test func releasingOptionCancelsTheCopyAndMovesTheOriginal() throws {
        try withColumn { browser, page, window, tabs in
            let y = try #require(page.rowMiddle(tabs[0].id.uuidString))
            let start = CGPoint(x: 120, y: y)
            let end = CGPoint(x: 120, y: y + ColumnLayout.step * 1.4)
            try mouse(.leftMouseDown, at: start, flags: .option, page: page, window: window)
            try mouse(.leftMouseDragged, at: end, flags: .option, page: page, window: window)
            let copyID = try #require(page.hand.dragging)
            #expect(copyID != tabs[0].id && browser.tabs.count == 4)
            let release = try #require(NSEvent.keyEvent(with: .flagsChanged, location: page.convert(end, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
            NSApp.sendEvent(release)
            #expect(page.hand.dragging == tabs[0].id && browser.tabs.count == 3)
            try mouse(.leftMouseUp, at: end, flags: [], page: page, window: window)
            #expect(browser.tabs.count == 3 && !browser.tabs.contains { $0.id == copyID })
            #expect(browser.tabs.contains { $0 === tabs[0] })
        }
    }
}
