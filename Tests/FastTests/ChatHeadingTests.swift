import AppKit
import SwiftUI
import Testing
@testable import Fast

/// An answer with headings (issue 91): one text with its blocks kept, each
/// where the column sets it, no bubble round any of them.
@MainActor
struct ChatHeadingTests {
    static let answer = """
    ## How tariffs work

    A tariff is a tax a government charges on goods when they cross its border. The importer pays it, and usually passes some of it on in the price.

    ### Who pays

    - **Importers** pay the duty at customs.
    - **Shoppers** pay part of it through higher prices.
    - **Exporters** may cut prices to stay competitive.

    The rate depends on the product and where it comes from.

    | Good | Rate |
    |---|---|
    | Steel | 25% |
    | Cars | 10% |

    In short: the tax is collected at the border, but its cost is shared.
    """

    @Test func anAnswerKeepsItsBlocks() {
        let blocks = ChatWords.blocks(Self.answer)
        #expect(blocks.count == 9)
        #expect(blocks.first == .heading("How tariffs work", level: 2))
        #expect(blocks[2] == .heading("Who pays", level: 3))
        #expect(blocks[3] == .item("**Importers** pay the duty at customs.", mark: "\u{2022}"))
        #expect(blocks[7] == .table([["Good", "Rate"], ["Steel", "25%"], ["Cars", "10%"]]))
    }

    @Test func sectionsStandApartAndListsTogether() {
        let blocks = ChatWords.blocks(Self.answer)
        let gaps = blocks.indices.dropFirst().map { ChatWords.gap(blocks[$0 - 1], blocks[$0]) }
        #expect(gaps == [8, 24, 8, 6, 6, 12, 12, 12])
    }

    @Test func headingsAreLargerThanTheirWords() {
        for size in [13, 13.5, 15] as [CGFloat] {
            #expect(ChatWords.headingSize(1, over: size) == ChatWords.headingSize(2, over: size))
            #expect(ChatWords.headingSize(2, over: size) > ChatWords.headingSize(3, over: size))
            #expect(ChatWords.headingSize(4, over: size) > size)
        }
    }

    @Test func onlyCardsLeaveTheWordsLine() {
        let blocks = ChatWords.blocks(Self.answer)
        #expect(blocks.indices.filter { !ChatWords.said(blocks[$0]) } == [7])
        #expect(!ChatWords.said(.code("yab open")))
        #expect(!ChatWords.wide(blocks[7]))
        #expect(ChatWords.wide(.table([["A", "B", "C", "D"], ["1", "2", "3", "4"]])))
    }

    /// Every kind of block, and words long enough to wrap.
    static let long = """
    ## Setting up a **local** build of the browser on a new Mac

    You need Xcode and about 20 GB free. See [the guide](https://example.com/guide) first.

    ### Steps

    1. Clone the repository and open it.
    2. Turn on the commit hooks, which check that each Swift file still parses before a commit is made.
    10. Build it.

    ```
    ./build.sh
    open "build/yab Dev.app"
    ```

    #### What each build is for

    | Build | Signed | Updates | Use |
    |---|---|---|---|
    | Dev | Ad hoc | Never | Working on Yab |
    | Release | Developer ID | Daily | Everyone else |

    That is all.
    """

    /// Math among words, as in lecture notes: scripts, roots, fractions,
    /// accents, and formulas long enough to break.
    static let math = #"""
    ### 1. Harmonic oscillator (the foundation)

    - Uses dimensionless variables with $q_0 = \sqrt{\hbar/m\omega}$ and $p_0 = \sqrt{m\omega\hbar}$. This gives $[X, Y] = i$ and $H/\hbar\omega = \frac{1}{2}(X^2 + Y^2)$.
    - Defines ladder operators $a = (X + iY)/\sqrt{2}$ with $[a, a^\dagger] = 1$, so $H = \hbar\omega(a^\dagger a + \frac{1}{2})$.
    - **Worked application, the thermal state:** $\rho_{th} = (1 - t)\sum t^n |n\rangle\langle n|$ with $t = e^{-\beta\hbar\omega}$. This gives a Gaussian position distribution with $\langle Q^2 \rangle = \frac{\hbar}{2m\omega} \coth \frac{\hbar\omega}{2k_B T}$.

    ### 2. Quantizing the electromagnetic field

    - Each mode obeys $(\partial_t^2 + \omega^2)\tilde{E} = 0$, with $\omega = c|k|$.
    - Quantization gives $[\hat{A}_\alpha(k), \hat{A}^\dagger_{\alpha'}(k')] = \delta_{\alpha\alpha'}\delta(k - k')$. This is justified two ways.

    Normal ordering leaves

    $$:H: = \sum_\alpha \int d^3k \, \hbar\omega \, \hat{A}^\dagger_\alpha \hat{A}_\alpha$$
    """#

    /// A line with math in it stands as high as a line of words, unless the
    /// math is truly tall: it was half as high again.
    @Test func mathKeepsItsLinesEven() {
        func height(_ text: String) -> CGFloat {
            NSHostingView(rootView: ChatWords(text: text, streaming: false, column: true).frame(width: 380)).fittingSize.height
        }
        let words = height("so x is one")
        #expect(height("so $x$ is one") <= words + 1)
        #expect(height("so $q_0 = 1$ is one") <= words + 1)
        #expect(height("so $\\frac{1}{2}$ is one") <= words + 3)
        #expect(height("so $\\frac{\\frac{a}{b}}{\\frac{c}{d}}$ is one") > words + 3)
    }

    /// What an answer written out costs, for comparing two builds of it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAB_FARM_OUT"] != nil), .enabled("needs a farm test screen") { await TestScreen.available })
    func cost() async throws {
        for (name, text) in [("words", Self.answer + "\n\n" + Self.long), ("math", Self.math)] {
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
            return seconds(usage.ru_utime) + seconds(usage.ru_stime)
        }
        var spent: [Double] = []
        for round in 0..<9 {
            let start = cpu()
            let host = ChatStreamStabilityTests.Host(ChatWords(text: text, streaming: false, fresh: true, column: true)
                .padding(16).frame(width: 380, height: 720, alignment: .top).background(Palette.ground))
            for frame in 0..<40 {
                try await Task.sleep(for: .milliseconds(50))
                if round == 0 { try host.save("\(name)-arrival-\(50 + frame * 50)") }
            }
            if round > 0 { spent.append((cpu() - start) * 1000) }
            host.close()
        }
        print("answer cost, \(name), cpu ms over 2 s:", spent.map { Int($0) }.sorted())
        }
    }

    /// The answers as the column draws them, light and dark, into YAB_FARM_OUT.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAB_FARM_OUT"] != nil))
    func picture() throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["YAB_FARM_OUT"]))
        for (name, text) in [("headings", Self.answer), ("long", Self.long), ("math", Self.math)] {
        for dark in [false, true] {
            let host = NSHostingView(rootView: ChatWords(text: text, streaming: false, column: true)
                .padding(16)
                .frame(width: 380, alignment: .leading)
                .foregroundStyle(Palette.ink)
                .background(Palette.ground)
                .environment(\.colorScheme, dark ? .dark : .light))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: host.frame.size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
        }
    }
}
