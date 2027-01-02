import AppKit
import SwiftUI
import Testing
@testable import Fast

/// One selection over a whole answer (issue 91): a drag from any of its
/// blocks to any other, and what is copied for it.
@Suite(.serialized, .enabled("needs a farm test screen") { await TestScreen.available }) @MainActor
struct AnswerSelectionTests {
    final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        /// Where the pointer is held, not the real one.
        var pointer = CGPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }

    final class Words: ObservableObject {
        @Published var text: String
        @Published var streaming = false
        var opened: [URL] = []
        init(_ text: String) { self.text = text }
    }

    struct Answer: View {
        @ObservedObject var words: Words
        var body: some View {
            ChatWords(text: words.text, streaming: words.streaming, partial: true, column: true)
                .environment(\.openURL, OpenURLAction { words.opened.append($0); return .handled })
        }
    }

    /// An answer in a window, pressed and dragged by real events.
    @MainActor final class Desk {
        let words: Words
        let window: KeyWindow
        let host: NSView
        let layer: AnswerSelectionView

        init(_ text: String, width: CGFloat = 380, height: CGFloat? = nil, dark: Bool = false) throws {
            words = Words(text)
            let answer = Answer(words: words).padding(16).frame(width: width, alignment: .leading)
                .foregroundStyle(Palette.ink).background(Palette.ground).environment(\.colorScheme, dark ? .dark : .light)
            let host = height == nil ? NSHostingView(rootView: AnyView(answer.fixedSize(horizontal: false, vertical: true)))
                : NSHostingView(rootView: AnyView(ScrollView { answer }.environment(\.answerEdges, EdgeInsets(top: 40, leading: 0, bottom: 60, trailing: 0))))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height ?? host.fittingSize.height)
            window = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            let screen = try #require(TestScreen.screen).visibleFrame
            window.setFrameOrigin(NSPoint(x: screen.minX + 32, y: screen.maxY - host.frame.height - 32))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            Self.settle()
            self.host = host
            func find(_ view: NSView) -> AnswerSelectionView? { (view as? AnswerSelectionView) ?? view.subviews.lazy.compactMap(find).first }
            layer = try #require(find(host))
        }

        static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        func send(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: layer.convert(point, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
            // What the window does with it: to the view it hits, then to that one.
            switch type {
            case .leftMouseDown:
                #expect(host.hitTest(host.superview!.convert(event.locationInWindow, from: nil)) === layer)
                layer.mouseDown(with: event)
            case .leftMouseDragged: layer.mouseDragged(with: event)
            default: layer.mouseUp(with: event)
            }
        }

        func drag(_ from: CGPoint, _ to: CGPoint, clicks: Int = 1) throws {
            try send(.leftMouseDown, from, clicks: clicks)
            try send(.leftMouseDragged, CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), clicks: clicks)
            try send(.leftMouseDragged, to, clicks: clicks)
            try send(.leftMouseUp, to, clicks: clicks)
        }

        /// Where `words` begin or end on screen.
        func place(_ words: String, end: Bool = false) throws -> CGPoint {
            for piece in layer.found() {
                let range = (piece.copy.laid as NSString).range(of: words)
                guard range.location != NSNotFound else { continue }
                let rects = piece.rects(range)
                let rect = try #require(end ? rects.last : rects.first)
                return CGPoint(x: end ? rect.maxX - 1 : rect.minX + 1, y: rect.minY + 6)
            }
            throw CocoaError(.fileNoSuchFile)
        }

        func picture(_ name: String) throws {
            guard let out = ProcessInfo.processInfo.environment["YAB_FARM_OUT"] else { return }
            Self.settle()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out).appendingPathComponent(name + ".png"))
        }

        func close() { window.close() }
    }

    static let copied = """
    How tariffs work

    A tariff is a tax a government charges on goods when they cross its border. The importer pays it, and usually passes some of it on in the price.

    Who pays

    \u{2022} Importers pay the duty at customs.
    \u{2022} Shoppers pay part of it through higher prices.
    \u{2022} Exporters may cut prices to stay competitive.

    The rate depends on the product and where it comes from.

    Good\tRate
    Steel\t25%
    Cars\t10%

    In short: the tax is collected at the border, but its cost is shared.
    """

    @Test func oneDragCopiesTheWholeAnswer() throws {
        let desk = try Desk(ChatHeadingTests.answer)
        defer { desk.close() }
        let first = try desk.place("How tariffs"), last = try desk.place("is shared.", end: true)
        try desk.drag(first, last)
        #expect(desk.layer.words == Self.copied)
        // Backward it is the same words.
        try desk.drag(last, first)
        #expect(desk.layer.words == Self.copied)

        // ⌘C and Edit's Copy go to who has the keys.
        #expect(desk.window.firstResponder === desk.layer)
        let board = NSPasteboard.general, was = board.string(forType: .string)
        defer {
            board.clearContents()
            if let was { board.setString(was, forType: .string) }
        }
        #expect(desk.window.firstResponder?.tryToPerform(#selector(NSText.copy(_:)), with: nil) == true)
        #expect(board.string(forType: .string) == Self.copied)
    }

    @Test func aDragStopsWhereItIsLet() throws {
        let desk = try Desk(ChatHeadingTests.answer)
        defer { desk.close() }
        try desk.drag(try desk.place("usually"), try desk.place("Shoppers pay", end: true))
        #expect(desk.layer.words == """
        usually passes some of it on in the price.

        Who pays

        \u{2022} Importers pay the duty at customs.
        \u{2022} Shoppers pay
        """)
        // Within one item its mark is not among the words.
        try desk.drag(try desk.place("Importers"), try desk.place("Importers pay", end: true))
        #expect(desk.layer.words == "Importers pay")
        // Out of the answer, over it and under it.
        try desk.drag(try desk.place("Good"), CGPoint(x: 100, y: desk.layer.bounds.maxY + 40))
        #expect(desk.layer.words.hasPrefix("Good\tRate\nSteel"))
        #expect(desk.layer.words.hasSuffix("cost is shared."))
        try desk.drag(try desk.place("Who pays", end: true), CGPoint(x: 100, y: -40))
        #expect(desk.layer.words.hasPrefix("How tariffs work\n\nA tariff"))
        #expect(desk.layer.words.hasSuffix("Who pays"))
    }

    @Test func clicksPickWordsAndBlocks() throws {
        let desk = try Desk(ChatHeadingTests.answer)
        defer { desk.close() }
        let at = try desk.place("importer pays")
        try desk.send(.leftMouseDown, at, clicks: 2)
        #expect(desk.layer.words == "importer")
        try desk.send(.leftMouseDragged, try desk.place("Shoppers"), clicks: 2)
        #expect(desk.layer.words.hasPrefix("importer pays it"))
        #expect(desk.layer.words.hasSuffix("\u{2022} Shoppers"))
        try desk.send(.leftMouseUp, at, clicks: 2)
        try desk.send(.leftMouseDown, at, clicks: 3)
        #expect(desk.layer.words.hasPrefix("A tariff is"))
        #expect(desk.layer.words.hasSuffix("in the price."))
        try desk.send(.leftMouseUp, at, clicks: 3)
        // A click lets go, ⇧ goes on from it, ⌘A has it all.
        try desk.send(.leftMouseDown, try desk.place("Who pays"))
        #expect(desk.layer.words.isEmpty)
        try desk.send(.leftMouseUp, try desk.place("Who pays"))
        try desk.send(.leftMouseDown, try desk.place("Importers", end: true), flags: .shift)
        try desk.send(.leftMouseUp, try desk.place("Importers", end: true))
        #expect(desk.layer.words == "Who pays\n\n\u{2022} Importers")
        desk.layer.selectAll(nil)
        #expect(desk.layer.words == Self.copied)
        #expect(AnswerSelectionView.escape(in: desk.window))
        #expect(desk.layer.words.isEmpty)
        #expect(!AnswerSelectionView.escape(in: desk.window))
    }

    @Test func aLinkStillOpens() throws {
        let desk = try Desk("Read [the guide](https://example.com/guide) first, then the rest.")
        defer { desk.close() }
        let at = try desk.place("guide")
        try desk.send(.leftMouseDown, at)
        try desk.send(.leftMouseUp, at)
        #expect(desk.words.opened == [URL(string: "https://example.com/guide")!])
        // Dragged from, it is words, and its icon nothing.
        try desk.drag(try desk.place("Read"), try desk.place("first", end: true))
        #expect(desk.words.opened.count == 1)
        #expect(desk.layer.words == "Read the guide first")
    }

    /// Yab's own pages and mail addresses open too, with no site's icon.
    @Test(arguments: ["yab://mail#thread=one|two", "yab://you#work", "mailto:sam@example.com"])
    func aLinkOffTheWebOpens(address: String) throws {
        let desk = try Desk("Read [the note](\(address)) first.")
        defer { desk.close() }
        let at = try desk.place("note")
        try desk.send(.leftMouseDown, at)
        try desk.send(.leftMouseUp, at)
        #expect(desk.words.opened.map(\.absoluteString) == [try #require(URL(string: address)).absoluteString])
        #expect(desk.layer.found().first?.copy.laid == "Read the note first.")
    }

    /// What `bench answer-links` reads in a test run.
    @Test func aTestRunFindsTheLinks() throws {
        let desk = try Desk("Read [the guide](https://example.com/guide) first.")
        defer { desk.close() }
        let mine = AnswerLinks.shared.live.allObjects.filter { $0.view === desk.layer }
        #expect(mine.count == 1)
        #expect(mine.first?.onScreen().contains { $0["url"] as? String == "https://example.com/guide" } == true)
    }

    @Test func mathIsCopiedAsTeX() throws {
        let desk = try Desk("Half is $\\frac{1}{2}$ of it, and $x = 1$ too.\n\n$$E = mc^2$$\n\n- [ ] done\n\n```\nlet a = 1\n\n  let b = 2\n```")
        defer { desk.close() }
        desk.layer.selectAll(nil)
        #expect(desk.layer.words == "Half is $\\frac{1}{2}$ of it, and $x = 1$ too.\n\n$$E = mc^2$$\n\n\u{2022} [ ] done\n\nlet a = 1\n\n  let b = 2")
        // Some of a formula is all of it.
        try desk.drag(try desk.place("Half"), try desk.place("\u{FFFC}", end: true))
        #expect(desk.layer.words == "Half is $\\frac{1}{2}$")
    }

    /// Letters are found by where SwiftUI put them: every one of these
    /// picked alone is itself, whatever stands before it.
    @Test func lettersAreFoundWhereTheyAre() throws {
        let words = "one 👨‍👩‍👧 two é office\nthree **bold** [link](https://a.b) `code` שלום four\nand a long line that wraps over the column's width for certain, five"
        let desk = try Desk(words)
        defer { desk.close() }
        for word in ["one", "👨‍👩‍👧", "two", "é", "office", "three", "bold", "link", "code", "שלום", "four", "wraps", "certain", "five"] {
            try desk.send(.leftMouseDown, try desk.place(word), clicks: 2)
            #expect(desk.layer.words == word)
            try desk.send(.leftMouseUp, try desk.place(word), clicks: 2)
        }
        // As many letters as SwiftUI laid out: none lost, none twice.
        for piece in desk.layer.found() {
            var at = 0
            for range in piece.lines.flatMap(\.letters).map(\.range).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                #expect(range.lowerBound <= at + 1, "a gap at \(at)")
                at = max(at, range.upperBound)
            }
            #expect(at == piece.copy.length)
        }
    }

    @Test func wideTablesCopyAsTheyRead() throws {
        let desk = try Desk("| Name | Date | Price | Notes |\n|---|---|---|---|\n| Alpha | May 1 | $10 | The first of them, with some more words to say about it |\n| Beta | May 2 | $20 | The second of them, with some more words to say about it |")
        defer { desk.close() }
        desk.layer.selectAll(nil)
        let words = desk.layer.words
        for word in ["Alpha", "Beta", "The first of them", "The second of them", "$20"] { #expect(words.contains(word), "\(word)") }
        #expect(words.range(of: "Alpha")!.lowerBound < words.range(of: "Beta")!.lowerBound)
    }

    @Test func whatIsPickedStaysAsMoreComes() throws {
        let desk = try Desk("First words here.\n\nSecond words")
        defer { desk.close() }
        desk.words.streaming = true
        Desk.settle()
        try desk.drag(try desk.place("words here"), try desk.place("Second", end: true))
        #expect(desk.layer.words == "words here.\n\nSecond")
        desk.words.text += " and more of them.\n\n- An item"
        Desk.settle()
        #expect(desk.layer.found().count == 3)
        #expect(desk.layer.words == "words here.\n\nSecond")
        // Other words in their place are not what was picked.
        desk.words.text = "Something else.\n\nEntirely new"
        Desk.settle()
        #expect(desk.layer.words.isEmpty)
    }

    @Test func oneAnswerAtATime() throws {
        let one = try Desk("One answer"), two = try Desk("Another answer")
        defer { one.close(); two.close() }
        one.layer.selectAll(nil)
        #expect(one.layer.words == "One answer")
        two.layer.selectAll(nil)
        #expect(one.layer.words.isEmpty)
        #expect(two.layer.words == "Another answer")
    }

    /// The answer's own menu stands on its words again, and gives way to
    /// Copy and the rest once some are picked.
    @Test func theMenuIsForWhatIsPicked() throws {
        let desk = try Desk("One answer")
        defer { desk.close() }
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: desk.layer.convert(CGPoint(x: 5, y: 5), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: desk.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        #expect(desk.layer.menu(for: event) == nil)
        desk.layer.selectAll(nil)
        #expect(desk.layer.menu(for: event)?.items.map(\.title) == ["Look Up \u{201C}One answer\u{201D}", "", "Copy"])
    }

    /// Held past the head or the field, the words go on under the pointer.
    @Test func aDragScrollsOnPastTheEnds() async throws {
        let desk = try Desk(ChatHeadingTests.answer, height: 220)
        defer { desk.close() }
        let clip = try #require(desk.layer.enclosingScrollView).contentView
        try desk.send(.leftMouseDown, try desk.place("How tariffs"))
        // Over the field, 30 into its 60.
        desk.window.pointer = CGPoint(x: 340, y: 30)
        try desk.send(.leftMouseDragged, desk.layer.convert(desk.window.pointer, from: nil))
        try await Task.sleep(for: .seconds(2))
        #expect(clip.bounds.maxY > clip.documentRect.maxY - 1)
        #expect(desk.layer.words.hasPrefix("How tariffs work"))
        #expect(desk.layer.words.contains("Cars"))
        // Let go, it stands still.
        try desk.send(.leftMouseUp, desk.layer.convert(desk.window.pointer, from: nil))
        desk.window.pointer = CGPoint(x: 100, y: 215)
        let stood = clip.bounds.origin
        try await Task.sleep(for: .milliseconds(200))
        #expect(clip.bounds.origin == stood)
    }

    /// A formula wider than the column still slides under the wheel.
    @Test func aWideFormulaSlides() throws {
        let desk = try Desk("Wide:\n\n$$a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p + q + r + s + t + u + v + w + x + y + z = 1$$")
        defer { desk.close() }
        func strips(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(strips) }
        let strip = try #require(strips(desk.host).first)
        let frame = try #require(desk.layer.found().last?.frame)
        #expect(desk.layer.strip(at: desk.layer.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)) === strip)
        #expect(desk.layer.strip(at: desk.layer.convert(CGPoint(x: 10, y: 5), to: nil)) == nil)
    }

    /// Math is drawn where its words left room, at any width: it was wrapped
    /// 10 wider than them, and stood on another line over other words.
    @Test func mathStandsInItsOwnRoom() throws {
        let text = #"- **IWOP (Fan Hong-yi):** write an operator as an integral of ket-bras, normal-order it, integrate as if the operators were ordinary numbers, then convert back. This technique is rarely found in textbooks. Applied to the scaling operator, it gives the squeeze operator: $S(r)|x\rangle = e^{-r/2}|e^{-r}x\rangle$, with $(\Delta X)^2 = \frac{1}{2}e^{-2r}$ and $(\Delta P)^2 = \frac{1}{2}e^{2r}$. The product stays at minimum uncertainty, and the generator is the dilation $(XP + PX)/2$."#
        for width in stride(from: 280 as CGFloat, through: 400, by: 5) {
            let desk = try Desk(text, width: width)
            defer { desk.close() }
            if width == 325 { try desk.picture("own-room") }
            let rep = try #require(desk.host.bitmapImageRepForCachingDisplay(in: desk.host.bounds))
            desk.host.cacheDisplay(in: desk.host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / desk.host.bounds.width
            let piece = try #require(desk.layer.found().first)
            var rooms = 0
            for line in piece.lines {
                for letter in line.letters where (piece.copy.laid as NSString).character(at: letter.range.lowerBound) == 0xFFFC {
                    rooms += 1
                    let room = desk.layer.convert(CGRect(x: letter.x.lowerBound, y: line.rect.minY, width: letter.x.upperBound - letter.x.lowerBound, height: line.rect.height), to: desk.host)
                    let top = desk.host.isFlipped ? room.minY : desk.host.bounds.height - room.maxY
                    // Ink in every fifth of it, so no part stands empty.
                    let columns = Int(room.minX * scale)..<Int(room.maxX * scale), rows = Int(top * scale)..<Int((top + room.height) * scale)
                    let inked = Set(columns.filter { x in rows.contains { y in (rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1) < 0.5 } }
                        .map { ($0 - columns.lowerBound) * 5 / columns.count })
                    #expect(inked.count >= 4, "an empty room at \(width)")
                }
            }
            // Every picture of its four formulas.
            #expect(rooms == piece.copy.atoms.map(\.range.length).reduce(0, +))
            #expect(piece.copy.atoms.count == 4)
        }
    }

    @Test func pictures() throws {
        for (name, text) in [("headings", ChatHeadingTests.answer), ("math", ChatHeadingTests.math)] {
            for dark in [false, true] {
                let desk = try Desk(text, dark: dark)
                defer { desk.close() }
                desk.layer.selectAll(nil)
                #expect(!desk.layer.words.isEmpty)
                try desk.picture("selected-\(name)-\(dark ? "dark" : "light")")
            }
        }
    }
}
