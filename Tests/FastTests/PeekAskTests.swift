import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Fast

/// What a peek's page asks comes up over the peek (#1356): its tab is in no
/// row, so nothing else would ever show the question or take its answer.
@MainActor @Suite(.serialized)
struct PeekAskTests {
    @MainActor private final class Scene {
        let id = UUID()
        let browser: Browser
        let source: Fast.Tab, page: Fast.Tab
        let window: NSWindow
        let peek = PeekView()

        init() {
            _ = NSApplication.shared
            browser = Browser(windowID: id)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            source = Fast.Tab(bench: true, configuration: configuration, factory: .webKitOnly)
            page = Fast.Tab(bench: true, configuration: configuration, factory: .webKitOnly)
            source.restore(url: URL(string: "https://billing.test/")!, title: "Billing")
            page.restore(url: URL(string: "https://files.test/invoice.pdf")!, title: "Invoice")
            window = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 1000, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            BrowserWindows.shared.register(window, for: browser)
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
            content.wantsLayer = true
            window.contentView = content
            peek.frame = content.bounds
            peek.browser = browser
            content.addSubview(peek)
            let asks = NSHostingView(rootView: AskLayer(browser: browser).ignoresSafeArea())
            asks.frame = content.bounds
            content.addSubview(asks)
            for tab in [source, page] { browser.prepare(tab) }
            browser.lay([source])
            browser.activeID = source.id
            browser.peekView = peek
        }

        func open() {
            browser.outside.append(page)
            source.peek = page
            browser.peeking = page
            browser.peekFrom = source.id
            peek.present(page, shy: false, instant: true)
        }

        /// The cards in sight in this window, from its top left.
        var cards: [CGRect] {
            AskView.all.allObjects.filter { $0.window === window && $0.showing }.compactMap {
                guard let screen = $0.probe?["screen"] as? [CGFloat] else { return nil }
                return CGRect(x: screen[0] - window.frame.minX, y: window.frame.maxY - screen[1] - screen[3],
                              width: screen[2], height: screen[3])
            }
        }

        func shows(_ count: Int) async throws -> Bool {
            try await Loaded.until(5) {
                window.contentView?.layoutSubtreeIfNeeded()
                return cards.count == count
            }
        }

        func key(_ code: UInt16, _ characters: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: characters,
                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }

        func end() {
            browser.dropAsks(source)
            browser.dropAsks(page)
            browser.peeking = nil
            browser.peekFrom = nil
            browser.peekView = nil
            window.contentView = nil
            // Forgotten first: a kept window's close posts an event, which
            // stops the run loop the tests are on, and the run with it.
            BrowserWindows.shared.forgetForTests(browser)
            window.close()
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
        }
    }

    @Test(arguments: [PageAsk.Kind.downloads, .download, .location, .confirm])
    func aPeeksQuestionStandsOverItsPage(kind: PageAsk.Kind) async throws {
        let scene = Scene()
        defer { scene.end() }
        scene.open()
        scene.browser.ask(PageAsk(kind: kind, host: "files.test", message: "invoice.pdf"), on: scene.page) { _, _ in }
        #expect(try await scene.shows(1), "The question waits where nobody can see it")
        let card = try #require(scene.cards.first)
        let web = scene.page.page
        let rect = web.convert(web.bounds, to: nil)
        let panel = CGRect(x: rect.minX, y: 700 - rect.maxY, width: rect.width, height: rect.height)
        #expect(panel.width < 1000 && panel.contains(card), "\(card) in \(panel)")
    }

    @Test func aPeekOpenedOverAQuestionKeepsBoth() async throws {
        let scene = Scene()
        defer { scene.end() }
        scene.browser.ask(PageAsk(kind: .location, host: "billing.test"), on: scene.source) { _, _ in }
        #expect(try await scene.shows(1))
        scene.open()
        scene.browser.ask(PageAsk(kind: .download, host: "files.test", message: "invoice.pdf"), on: scene.page) { _, _ in }
        #expect(try await scene.shows(2))
        // The peek put by: its question goes with it and waits there.
        scene.browser.hidePeek()
        #expect(try await scene.shows(1))
        #expect(scene.page.asks.count == 1)
        scene.browser.followPeek()
        #expect(try await scene.shows(2))
    }

    @Test(arguments: [true, false])
    func returnAndEscapeAnswerThePeekBeforeEscapeClosesIt(allow: Bool) async throws {
        let scene = Scene()
        defer { scene.end() }
        scene.open()
        var said: [Bool] = []
        scene.browser.ask(PageAsk(kind: .download, host: "files.test", message: "invoice.pdf"), on: scene.page) { reply, _ in
            if case .yes = reply { said.append(true) } else { said.append(false) }
        }
        scene.window.makeFirstResponder(scene.page.page)
        let view = ContentView(browser: scene.browser)
        #expect(view.take(allow ? scene.key(36, "\r") : scene.key(53, "\u{1b}")))
        #expect(said == [allow])
        #expect(scene.page.asks.isEmpty)
        #expect(scene.browser.peeking === scene.page)
    }

    /// A prompt's or a sign-in's field keeps Escape, which cancels the
    /// question and leaves the peek.
    @Test(arguments: [PageAsk.Kind.prompt, .signIn("Files")])
    func escapeInAQuestionsOwnFieldLeavesThePeekUp(kind: PageAsk.Kind) async throws {
        let scene = Scene()
        defer { scene.end() }
        scene.open()
        var said: [Bool] = []
        scene.browser.ask(PageAsk(kind: kind, host: "files.test", message: "Name?"), on: scene.page) { reply, _ in
            if case .yes = reply { said.append(true) } else { said.append(false) }
        }
        #expect(try await scene.shows(1))
        #expect(try await Loaded.until(5) { scene.window.firstResponder is NSText }, "The field has the keys as the card comes")
        let escape = scene.key(53, "\u{1b}")
        if !ContentView(browser: scene.browser).take(escape) { scene.window.firstResponder?.keyDown(with: escape) }
        #expect(said == [false])
        #expect(scene.page.asks.isEmpty)
        #expect(scene.browser.peeking === scene.page)
    }

    /// One of the row's own tabs, asking since before it was looked at: its
    /// question comes down over the peek, and waits on the tab again after.
    @Test(arguments: [true, false])
    func aRowTabsWaitingQuestionComesUpInItsPeek(close: Bool) async throws {
        let scene = Scene()
        defer { scene.end() }
        let browser = scene.browser, page = scene.page
        browser.lay([scene.source, page])
        var said = 0
        browser.ask(PageAsk(kind: .download, host: "files.test", message: "invoice.pdf"), on: page) { _, _ in said += 1 }
        #expect(page.asks.first?.parked == true)
        browser.peekLive(page)
        #expect(try await scene.shows(1), "The question waits where nobody can see it")
        if close { browser.closePeek() } else { browser.hidePeek() }
        #expect(try await scene.shows(0))
        #expect(page.asks.first?.parked == true, "Behind again: the tab's mark says it is asking")
        browser.peekLive(page)
        #expect(try await scene.shows(1))
        scene.window.makeFirstResponder(page.page)
        #expect(ContentView(browser: browser).take(scene.key(36, "\r")))
        #expect(said == 1 && page.asks.isEmpty)
        #expect(browser.peeking === page)
    }
}
