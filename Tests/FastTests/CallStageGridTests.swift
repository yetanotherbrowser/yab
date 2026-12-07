import AppKit
import Foundation
import Testing
import WebKit
@testable import Fast

// The call window's grid (#1255): as many people as the window has room
// for, up to Meet's own 49, not four whatever its size. Read over a page
// of Meet tiles made up here: a name each, no camera, and with `me` your
// own mirrored camera first, as Meet shows you.
@MainActor
@Suite(.serialized, .closesStage, .enabled("Needs a screen it may show windows on") { await TestScreen.available })
struct CallStageGridTests {
    final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    static let names = ["Ada", "Ben", "Cleo", "Dev", "Eli", "Fay", "Gus", "Hana", "Ivo", "Jun", "Kai", "Lea",
                        "Max", "Noor", "Oti", "Pia", "Quin", "Rui", "Sol", "Tess", "Uma", "Vic", "Wren", "Xia",
                        "Yan", "Zoe"]

    /// The page shown last, in its window: closed when the next opens, so
    /// one page at a time runs its stage, and after every test (ClosesStage).
    static var open: NSWindow?

    static func closeStage() {
        open?.close()
        open?.contentView = nil
        open = nil
    }

    /// A Meet page with `people` tiles (keys p0, p1…), those in `hands`
    /// with a hand up, and with `me` your mirrored camera first (key me):
    /// a tile of its own, or with `floating` at that point over the
    /// others' tiles (320 by 180, in a row), as Meet shows you either way.
    static func page(_ people: Int, me: Bool = false, floating: CGPoint? = nil, hands: Set<Int> = [],
                     size: CGSize) async throws -> WKWebView {
        var tiles = (0..<people).map { i in
            let name = names[i % names.count] + (i >= names.count ? " \(i / names.count + 1)" : "")
            return "<div data-participant-id=\"p\(i)\"><span class=\"notranslate\">\(name)</span>\(hands.contains(i) ? "<i>front_hand</i>" : "")</div>"
        }
        if me {
            tiles.insert("<div data-participant-id=\"me\"\(floating.map { " style=\"position:absolute;left:\(Int($0.x))px;top:\(Int($0.y))px\"" } ?? "")><video autoplay muted playsinline style=\"transform:scaleX(-1)\"></video><span class=\"notranslate\">Me</span></div>", at: 0)
        }
        let html = """
            <html><style>div[data-participant-id] { display:inline-block; width:320px; height:180px; vertical-align:top; overflow:hidden; }
            video { width:100%; height:100%; }</style>
            <body style="margin:0;overflow:hidden;background:#202124">\(tiles.joined())
            <script>
            const v = document.querySelector('video');
            if (v) {
              const c = document.createElement('canvas'); c.width = 320; c.height = 180;
              const g = c.getContext('2d');
              setInterval(() => { g.fillStyle = '#3d6b8c'; g.fillRect(0, 0, 320, 180); g.fillStyle = '#e8c07a';
                                  g.beginPath(); g.arc(160, 80, 40 + 4 * Math.sin(Date.now() / 300), 0, 7); g.fill(); }, 50);
              v.srcObject = c.captureStream(20); v.play();
            }
            </script></body></html>
            """
        closeStage()
        let screen = try #require(TestScreen.screen)
        let web = WKWebView(frame: NSRect(origin: .zero, size: size))
        // In a window, as in the app: WebKit plays no video offscreen. On
        // the screen tests may use, never a built-in one kept for people.
        let window = NSWindow(contentRect: web.frame.offsetBy(dx: screen.visibleFrame.minX + 40, dy: screen.visibleFrame.minY + 40),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        open = window
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { go in
            loaded.done = go
            web.loadHTMLString(html, baseURL: URL(string: "https://meet.google.com/abc-defg-hij"))
        }
        web.navigationDelegate = nil
        if me {
            var playing = false
            for _ in 0..<60 where !playing {
                playing = try await web.callAsyncJavaScript("return document.querySelector('video').videoWidth > 0;",
                                                            arguments: [:], in: nil, contentWorld: .page) as? Bool == true
                if !playing { try await Task.sleep(for: .milliseconds(50)) }
            }
            try #require(playing, "your camera never played, so nobody is you")
        }
        return web
    }

    /// What the stage shows in a window of `window` points, over a page
    /// twice its size: its places in order (keys, "+more" the count of
    /// the rest) and that count.
    struct Shown {
        let web: WKWebView
        let keys: [String]
        let more: Int
        /// Who is small in the corner, if anyone.
        let corner: String
        /// The places on the grid: everyone shown but the corner's.
        var people: [String] { keys.filter { $0 != "+more" && $0 != corner } }
    }

    static func shown(_ people: Int, me: Bool = false, floating: CGPoint? = nil, hands: Set<Int> = [], names: Bool = false,
                      in window: CGSize) async throws -> Shown {
        let page = CGSize(width: window.width * 2, height: window.height * 2)
        let web = try await Self.page(people, me: me, floating: floating, hands: hands, size: page)
        let size: [String: Double] = ["w": window.width, "x": 0, "y": 0, "cw": page.width, "ch": page.height]
        let grid = try await web.callAsyncJavaScript(
            CallStage.source + "\nwindow.__yabCall.size(s); window.__yabCall.on(s.w); window.__yabCall.names(n); return window.__yabCall.grid();",
            arguments: ["s": size, "n": names ? 1 : 0], in: nil, contentWorld: CallStage.world)
        let answer = try #require(grid as? [String: Any])
        return Shown(web: web, keys: try #require(answer["keys"] as? [String]), more: answer["more"] as? Int ?? 0,
                     corner: answer["corner"] as? String ?? "")
    }

    static let small = CGSize(width: 352, height: 198)

    /// The window as it first floats: two by two, three, you, and the
    /// count of the rest on your place.
    @Test func smallWindowKeepsTwoByTwo() async throws {
        let s = try await Self.shown(8, me: true, in: Self.small)
        #expect(s.people == ["p0", "p1", "p2", "me"])
        #expect(s.more == 5)
    }

    /// Four on the call without you in the small window: all four, not
    /// three and a count of one as before #1255.
    @Test func fourWithoutYou() async throws {
        let s = try await Self.shown(4, in: Self.small)
        #expect(s.people.count == 4 && s.more == 0)
    }

    /// Three and you: you the fourth place.
    @Test func threeAndYou() async throws {
        let s = try await Self.shown(3, me: true, in: Self.small)
        #expect(s.people == ["p0", "p1", "p2", "me"] && s.more == 0)
    }

    /// Three on the call, whatever the window: three.
    @Test func three() async throws {
        #expect(try await Self.shown(3, in: Self.small).people.count == 3)
        #expect(try await Self.shown(3, in: CGSize(width: 1280, height: 720)).people.count == 3)
    }

    /// Room for everyone: everyone, and no count.
    @Test func roomForEveryone() async throws {
        let s = try await Self.shown(8, in: CGSize(width: 704, height: 396))
        #expect(s.people.count == 8 && s.more == 0)
    }

    /// You take the last place.
    @Test func youTakeTheLastPlace() async throws {
        let s = try await Self.shown(5, me: true, in: CGSize(width: 704, height: 396))
        #expect(s.people.count == 6 && s.people.last == "me" && s.more == 0)
    }

    /// More than fit: the window's worth, the last place the count. 704
    /// by 396 holds 25; a big window, Meet's 49.
    @Test func moreThanFit() async throws {
        let mid = try await Self.shown(60, in: CGSize(width: 704, height: 396))
        #expect(mid.people.count == 24 && mid.keys.last == "+more" && mid.more == 36)
        let big = try await Self.shown(60, me: true, in: CGSize(width: 1280, height: 720))
        #expect(big.people.count == 49 && big.people.last == "me" && big.more == 12)
    }

    /// A window much wider than tall grows a second row.
    @Test func wideWindow() async throws {
        #expect(try await Self.shown(8, in: CGSize(width: 600, height: 240)).people.count == 8)
    }

    /// Too small for more than one: one.
    @Test func compact() async throws {
        #expect(try await Self.shown(8, in: CGSize(width: 260, height: 146)).keys.count == 1)
    }

    /// A hand up off the grid takes the quietest place at once; one kept
    /// but not shown (the fourth, under the count) swaps with it.
    @Test func handTakesAPlace() async throws {
        let off = try await Self.shown(8, hands: [6], in: Self.small)
        #expect(off.people.contains("p6") && !off.people.contains("p0"))
        let kept = try await Self.shown(8, hands: [3], in: Self.small)
        #expect(kept.people == ["p3", "p1", "p2"] && kept.more == 5)
    }

    /// Meet has you in a tile of your own: so does the window, however
    /// few are on the call.
    @Test func youInATile() async throws {
        let one = try await Self.shown(1, me: true, in: Self.small)
        #expect(one.people == ["p0", "me"] && one.corner == "")
        let two = try await Self.shown(2, me: true, in: Self.small)
        #expect(two.people == ["p0", "p1", "me"] && two.corner == "")
    }

    /// Over the first tile; across the first two, a third over each.
    static let over = CGPoint(x: 20, y: 20)
    static let across = CGPoint(x: 200, y: 100)

    /// Meet has you floating over the others: the window has you small in
    /// the corner, however many are on the call, every place theirs, and
    /// the count of the rest on your picture.
    @Test func youFloating() async throws {
        let one = try await Self.shown(1, me: true, floating: Self.over, in: Self.small)
        #expect(one.people == ["p0"] && one.corner == "me")
        let many = try await Self.shown(8, me: true, floating: Self.over, in: Self.small)
        #expect(many.people == ["p0", "p1", "p2", "p3"] && many.keys.contains("+more") && many.more == 4 && many.corner == "me")
        let straddling = try await Self.shown(3, me: true, floating: Self.across, in: Self.small)
        #expect(straddling.people == ["p0", "p1", "p2"] && straddling.corner == "me")
        let big = try await Self.shown(8, me: true, floating: Self.over, in: CGSize(width: 704, height: 396))
        #expect(big.people.count == 8 && big.more == 0 && big.corner == "me")
    }

    /// Pictures of the stage for a review, written only when
    /// YAB_CALL_GRID_PICTURES names a folder.
    @Test func pictures() async throws {
        guard let folder = ProcessInfo.processInfo.environment["YAB_CALL_GRID_PICTURES"] else { return }
        let sizes = [Self.small, CGSize(width: 600, height: 240), CGSize(width: 704, height: 396),
                     CGSize(width: 1280, height: 720)]
        func picture(_ name: String, _ shown: Shown) async throws {
            try await Task.sleep(for: .milliseconds(700))
            let image = try await shown.web.takeSnapshot(configuration: nil)
            let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        for size in sizes {
            for people in [6, 8, 24, 60] {
                try await picture("\(Int(size.width))x\(Int(size.height))-\(people)", try await Self.shown(people, me: true, in: size))
            }
        }
        try await picture("352x198-1-in-a-tile", try await Self.shown(1, me: true, in: Self.small))
        try await picture("352x198-1-floating", try await Self.shown(1, me: true, floating: Self.over, in: Self.small))
        try await picture("352x198-8-floating", try await Self.shown(8, me: true, floating: Self.over, in: Self.small))
        try await picture("704x396-8-floating", try await Self.shown(8, me: true, floating: Self.over, in: CGSize(width: 704, height: 396)))
        // Four without you in the first window; names up on the smallest tiles.
        try await picture("352x198-4-without-you", try await Self.shown(4, in: Self.small))
        try await picture("352x198-8-names", try await Self.shown(8, me: true, names: true, in: Self.small))
        try await picture("600x240-24-names", try await Self.shown(24, me: true, names: true, in: CGSize(width: 600, height: 240)))
        try await picture("1280x720-60-names", try await Self.shown(60, me: true, names: true, in: CGSize(width: 1280, height: 720)))
    }
}

/// Closes the grid tests' stage window after each test, thrown or not,
/// so no page and its camera timer outlive the suite.
struct ClosesStage: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        do { try await function() } catch {
            await CallStageGridTests.closeStage()
            throw error
        }
        await CallStageGridTests.closeStage()
    }
}

extension Trait where Self == ClosesStage {
    static var closesStage: Self { Self() }
}
