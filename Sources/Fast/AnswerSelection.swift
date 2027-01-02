import AppKit
import SwiftUI

// One selection over a whole answer. SwiftUI selects inside one Text only,
// and an answer is a Text for each paragraph, item and cell, so a drag
// stopped where its paragraph did. Here the words are drawn as they were
// and take no clicks; one view behind them all (AnswerSelectionView) has
// the mouse, finds the letters where SwiftUI laid them out
// (Text.LayoutKey), and washes and copies what is picked.

// MARK: - what the blocks say

/// Words as they are laid out, and what is copied for them: math is a
/// picture on screen and TeX on the clipboard, a link's icon is nothing.
struct AnswerCopy: Equatable {
    /// Something picked whole or not at all, `range` of `laid`.
    struct Atom: Equatable {
        let range: NSRange
        let copy: String
    }

    /// A picture in a line, as text has it.
    static let picture = "\u{FFFC}"

    private(set) var laid = ""
    private(set) var atoms: [Atom] = []

    init(_ words: String = "") { laid = words }

    /// A picture that is all there is: math set apart.
    static func whole(_ copy: String) -> AnswerCopy {
        var out = AnswerCopy()
        out.add(picture, copiedAs: copy)
        return out
    }

    var length: Int { laid.utf16.count }

    mutating func add(_ words: String) { laid += words }

    mutating func add(_ words: String, copiedAs copy: String) {
        atoms.append(Atom(range: NSRange(location: length, length: words.utf16.count), copy: copy))
        laid += words
    }

    /// `range` inside the words, no letter or formula cut in two.
    func snapped(_ range: NSRange) -> NSRange {
        let low = min(max(0, range.location), length), high = min(max(low, NSMaxRange(range)), length)
        guard high > low else { return NSRange(location: low, length: 0) }
        var out = (laid as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: low, length: high - low))
        for atom in atoms where NSIntersectionRange(atom.range, out).length > 0 { out = NSUnionRange(out, atom.range) }
        return out
    }

    /// What is copied for `range`.
    func text(_ range: NSRange) -> String {
        let range = snapped(range), words = laid as NSString
        var out = "", at = range.location
        for atom in atoms where NSIntersectionRange(atom.range, range).length > 0 {
            out += words.substring(with: NSRange(location: at, length: atom.range.location - at)) + atom.copy
            at = NSMaxRange(atom.range)
        }
        return out + words.substring(with: NSRange(location: at, length: NSMaxRange(range) - at))
    }

    /// The word at `offset`, as a double click picks it.
    func word(at offset: Int) -> NSRange {
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        return snapped(NSAttributedString(string: laid).doubleClick(at: min(max(0, offset), length - 1)))
    }
}

/// One Text of an answer, or a picture standing for one.
struct AnswerSpan {
    /// Between it and the words before it, when both are copied.
    var before: String
    /// A list's mark, copied when its item is from its start.
    let mark: String
    let copy: () -> AnswerCopy
    let place: Anchor<CGRect>
    let laid: Text.LayoutKey.AnchoredLayout?
}

/// An answer's spans, in reading order.
struct AnswerSpans: PreferenceKey {
    static var defaultValue: [AnswerSpan] { [] }
    static func reduce(value: inout [AnswerSpan], nextValue: () -> [AnswerSpan]) { value += nextValue() }
}

extension View {
    /// The one Text in here can be picked, as part of its answer. `copy` is
    /// asked for only once the pointer is among the words.
    func answerSpan(before: String = "\n", mark: String = "", _ copy: @escaping () -> AnswerCopy) -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
            Color.clear.anchorPreference(key: AnswerSpans.self, value: .bounds) { place in
                [AnswerSpan(before: before, mark: mark, copy: copy, place: place, laid: layouts.first)]
            }
        }
    }

    /// Text that is no words of the answer: an unseen copy, a list's mark.
    func notAnswerSpan() -> some View {
        transformPreference(Text.LayoutKey.self) { $0 = [] }
    }

    /// Its words picked as one, over all their blocks.
    func answerSelection() -> some View {
        textSelection(.disabled)
            .allowsHitTesting(false)
            .backgroundPreferenceValue(AnswerSpans.self) { spans in
                GeometryReader { room in AnswerSelectionLayer(spans: spans, room: room) }
            }
            // Its own: an answer inside another view's words is not theirs.
            .transformPreference(AnswerSpans.self) { $0 = [] }
    }
}

extension EnvironmentValues {
    /// What stands over a scroll's ends: a drag scrolls from there on.
    @Entry var answerEdges = EdgeInsets()
}

// MARK: - where the letters are

/// A place between two letters of an answer.
struct AnswerSpot: Comparable {
    var span: Int
    var offset: Int
    static func < (a: AnswerSpot, b: AnswerSpot) -> Bool { (a.span, a.offset) < (b.span, b.offset) }
}

/// A span with its place found: its lines and their letters.
struct AnswerPiece {
    struct Letter {
        /// `range` of the span's words, `x` across.
        var range: Range<Int>
        var x: ClosedRange<CGFloat>
        var leftward: Bool
        /// Math goes under its line: the wash goes with it.
        var foot: CGFloat
        var link: URL?
    }

    struct Line {
        var rect: CGRect
        var letters: [Letter]
        var end: Int
    }

    let before: String
    let mark: String
    let copy: AnswerCopy
    let frame: CGRect
    let lines: [Line]

    init(before: String, mark: String, copy: AnswerCopy, frame: CGRect, origin: CGPoint = .zero, layout: Text.Layout? = nil) {
        self.before = before
        self.mark = mark
        self.copy = copy
        self.frame = frame
        lines = layout.map { Self.lines($0, at: origin, in: copy) } ?? []
    }

    /// SwiftUI counts the letters anew in each paragraph of a Text, so a
    /// line with a first letter, or with none, begins the next one.
    private static func lines(_ layout: Text.Layout, at origin: CGPoint, in copy: AnswerCopy) -> [Line] {
        let words = copy.laid as NSString
        var starts: [Int] = [], at = 0
        while at < words.length {
            starts.append(at)
            at = NSMaxRange(words.paragraphRange(for: NSRange(location: at, length: 0)))
        }
        guard let zero = layout.flatMap({ $0.flatMap(\.characterIndices) }).min() else { return [] }
        var out: [Line] = []
        var paragraph = -1
        for line in layout {
            let rect = line.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
            var letters: [Letter] = []
            for run in line {
                let link = run[LinkSpot.self]?.url
                let foot = run[MathSpot.self].map { origin.y + line.typographicBounds.origin.y + $0.picture.descent } ?? rect.maxY
                for glyph in run {
                    let indices = glyph.characterIndices.map { zero.distance(to: $0) }
                    guard let low = indices.min(), let high = indices.max() else { continue }
                    let box = glyph.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                    letters.append(Letter(range: low..<high + 1, x: box.minX...max(box.minX, box.maxX),
                                          leftward: run.layoutDirection == .rightToLeft, foot: foot, link: link))
                }
            }
            if letters.isEmpty || letters.contains(where: { $0.range.lowerBound == 0 }) { paragraph += 1 }
            let base = starts.indices.contains(paragraph) ? starts[paragraph] : words.length
            for index in letters.indices {
                let range = letters[index].range
                letters[index].range = min(base + range.lowerBound, words.length)..<min(base + range.upperBound, words.length)
            }
            out.append(Line(rect: rect, letters: letters, end: letters.map(\.range.upperBound).max() ?? base))
        }
        // A letter goes on to the next one: an emoji is many units and one glyph.
        for index in out.indices {
            let next = out.indices.contains(index + 1) ? out[index + 1].letters.map(\.range.lowerBound).min() : nil
            let stop = words.length == 0 ? 0 : NSMaxRange(words.paragraphRange(for: NSRange(location: min(out[index].letters.first?.range.lowerBound ?? 0, words.length - 1), length: 0)))
            let end = min(next ?? words.length, stop)
            let begins = Set(out[index].letters.map(\.range.lowerBound)).sorted()
            for at in out[index].letters.indices {
                let range = out[index].letters[at].range
                let after = begins.first { $0 > range.lowerBound } ?? max(end, range.upperBound)
                out[index].letters[at].range = range.lowerBound..<max(range.upperBound, after)
            }
            out[index].end = max(out[index].end, end)
        }
        return out
    }

    /// The letter at `point`, and whether it is past the letter's middle.
    private func letter(at point: CGPoint) -> (letter: Letter, past: Bool)? {
        let line = lines.filter { !$0.letters.isEmpty }.min { Self.off(point.y, $0.rect.minY...$0.rect.maxY) < Self.off(point.y, $1.rect.minY...$1.rect.maxY) }
        guard let letter = line?.letters.min(by: { Self.off(point.x, $0.x) < Self.off(point.x, $1.x) }) else { return nil }
        let right = point.x > (letter.x.lowerBound + letter.x.upperBound) / 2
        return (letter, right != letter.leftward)
    }

    /// The place between letters nearest `point`.
    func offset(at point: CGPoint) -> Int {
        guard let (letter, past) = letter(at: point) else { return point.x < frame.midX ? 0 : copy.length }
        return past ? letter.range.upperBound : letter.range.lowerBound
    }

    /// The letter under `point`, for the word it is in.
    func under(_ point: CGPoint) -> Int { letter(at: point)?.letter.range.lowerBound ?? 0 }

    /// Where the wash goes for `range`: on its letters, line joined to line.
    func rects(_ range: NSRange) -> [CGRect] {
        let range = copy.snapped(range)
        guard range.length > 0 else { return [] }
        guard !lines.isEmpty else { return copy.length > 0 ? [frame] : [] }
        let picked = lines.map { line in
            line.letters.filter { $0.range.lowerBound < NSMaxRange(range) && $0.range.upperBound > range.location }.sorted { $0.x.lowerBound < $1.x.lowerBound }
        }
        var out: [CGRect] = []
        for (index, letters) in picked.enumerated() {
            var foot = letters.map(\.foot).max() ?? 0
            if picked.indices.contains(index + 1), !picked[index + 1].isEmpty { foot = max(foot, lines[index + 1].rect.minY) }
            var from: CGFloat?, to: CGFloat = 0
            func end() {
                if let from { out.append(CGRect(x: from, y: lines[index].rect.minY, width: to - from, height: foot - lines[index].rect.minY)) }
            }
            for letter in letters {
                if from != nil, letter.x.lowerBound <= to + 0.5 { to = max(to, letter.x.upperBound); continue }
                end()
                (from, to) = (letter.x.lowerBound, letter.x.upperBound)
            }
            end()
        }
        return out
    }

    /// Each link's words, a rect for each line they are on.
    var links: [(rect: CGRect, url: URL)] {
        lines.flatMap { line in
            line.letters.reduce(into: [(rect: CGRect, url: URL)]()) { out, letter in
                guard let url = letter.link else { return }
                let rect = CGRect(x: letter.x.lowerBound, y: line.rect.minY, width: letter.x.upperBound - letter.x.lowerBound, height: line.rect.height)
                if let last = out.last, last.url == url, abs(last.rect.maxX - rect.minX) < 1 { out[out.count - 1].rect = last.rect.union(rect) }
                else { out.append((rect, url)) }
            }
        }
    }

    /// How far `value` is from `range`.
    static func off(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
        max(range.lowerBound - value, value - range.upperBound, 0)
    }
}

extension [AnswerPiece] {
    /// The span at `point`: the nearest down, then across.
    func span(at point: CGPoint) -> Int? {
        indices.min { a, b in
            let one = self[a].frame, two = self[b].frame
            return (AnswerPiece.off(point.y, one.minY...one.maxY), AnswerPiece.off(point.x, one.minX...one.maxX))
                < (AnswerPiece.off(point.y, two.minY...two.maxY), AnswerPiece.off(point.x, two.minX...two.maxX))
        }
    }

    /// Over the answer is its start and under it its end, as in any text.
    func spot(at point: CGPoint) -> AnswerSpot? {
        guard let span = span(at: point) else { return nil }
        if point.y < (map(\.frame.minY).min() ?? 0) { return AnswerSpot(span: 0, offset: 0) }
        if point.y > (map(\.frame.maxY).max() ?? 0) { return AnswerSpot(span: count - 1, offset: self[count - 1].copy.length) }
        return AnswerSpot(span: span, offset: self[span].offset(at: point))
    }

    /// The parts of the spans from `low` to `high`; none for a span only touched.
    func parts(_ low: AnswerSpot, _ high: AnswerSpot) -> [(span: Int, range: NSRange)] {
        guard low < high, high.span < count else { return [] }
        var low = low, high = high
        while low.span < high.span, low.offset >= self[low.span].copy.length { low = AnswerSpot(span: low.span + 1, offset: 0) }
        while low.span < high.span, high.offset == 0 { high = AnswerSpot(span: high.span - 1, offset: self[high.span - 1].copy.length) }
        return (low.span...high.span).map { span in
            let from = span == low.span ? low.offset : 0, to = span == high.span ? high.offset : self[span].copy.length
            return (span, self[span].copy.snapped(NSRange(location: from, length: Swift.max(0, to - from))))
        }
    }

    /// What is copied from `low` to `high`, laid out as it reads.
    func text(_ low: AnswerSpot, _ high: AnswerSpot) -> String {
        let parts = parts(low, high)
        return parts.enumerated().reduce(into: "") { out, part in
            let piece = self[part.element.span]
            if part.offset > 0 { out += piece.before }
            // A mark is an item's among others, not a word's picked in it.
            if parts.count > 1, part.element.range.location == 0 { out += piece.mark }
            out += piece.copy.text(part.element.range)
        }
    }
}

// MARK: - the mouse

private struct AnswerSelectionLayer: NSViewRepresentable {
    let spans: [AnswerSpan]
    let room: GeometryProxy

    func makeNSView(context: Context) -> AnswerSelectionView { AnswerSelectionView() }

    func updateNSView(_ view: AnswerSelectionView, context: Context) {
        view.openURL = context.environment.openURL
        view.edges = context.environment.answerEdges
        let placed = spans.map { span in (span: span, frame: room[span.place], origin: span.laid.map { room[$0.origin] } ?? .zero) }
        view.show {
            placed.map { AnswerPiece(before: $0.span.before, mark: $0.span.mark, copy: $0.span.copy(), frame: $0.frame, origin: $0.origin, layout: $0.span.laid?.layout) }
        }
    }
}

/// Behind an answer's words: the mouse, the wash under what is picked, the
/// links and their tips, and Copy. One answer has a selection at a time.
final class AnswerSelectionView: NSView, NSMenuItemValidation, NSServicesMenuRequestor {
    private static weak var current: AnswerSelectionView?

    var openURL: OpenURLAction?
    var edges = EdgeInsets()
    /// Found when first asked for: an answer being written lays out many
    /// times a second, and nobody is picking words in most of them.
    private(set) lazy var pieces: [AnswerPiece] = []
    private var find: (() -> [AnswerPiece])?
    /// The first thing pressed, whole: a letter's side, a word or a block.
    private var anchor: (low: AnswerSpot, high: AnswerSpot)?
    private(set) var picked: (low: AnswerSpot, high: AnswerSpot)?
    /// What the pressed clicks pick by: 1 letters, 2 words, 3 blocks.
    private var unit = 1
    private var pressed: (point: CGPoint, link: URL?)?
    private var edge: Timer?
    private var outside: Any?
    private let wash = CAShapeLayer()
    private let links = LinkSpots()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(wash)
        links.view = self
        links.read = { [weak self] in self?.found().flatMap(\.links) ?? [] }
        if Store.testing { AnswerLinks.shared.live.add(links) }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The words laid out, maybe anew.
    func show(_ find: @escaping () -> [AnswerPiece]) {
        self.find = find
        guard let picked else { return }
        let old = pieces, new = found()
        // More words came after them: what was picked is still. Other words
        // in their place are nobody's pick.
        let same = new.count > picked.high.span && (picked.low.span...picked.high.span).allSatisfy { span in
            let end = span == picked.high.span ? picked.high.offset : old[span].copy.length
            return new[span].copy.length >= end && old[span].copy.text(NSRange(location: 0, length: end)) == new[span].copy.text(NSRange(location: 0, length: end))
        }
        same ? draw() : clear()
    }

    func found() -> [AnswerPiece] {
        if let find {
            pieces = find()
            self.find = nil
        }
        return pieces
    }

    // MARK: picking

    var words: String { picked.map { found().text($0.low, $0.high) } ?? "" }

    func clear() {
        anchor = nil
        pick(nil)
    }

    private func pick(_ now: (low: AnswerSpot, high: AnswerSpot)?) {
        picked = now.flatMap { $0.low < $0.high ? $0 : nil }
        if picked != nil {
            if Self.current !== self { Self.current?.clear() }
            Self.current = self
            watch()
        } else {
            if Self.current === self { Self.current = nil }
            if let outside { NSEvent.removeMonitor(outside) }
            outside = nil
        }
        draw()
    }

    /// A press anywhere else lets the words go. Its own presses and the
    /// scroll's bar don't come to that.
    private func watch() {
        guard outside == nil else { return }
        outside = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === window else { return event }
            let hit = hit(event)
            if hit !== self, !(hit is NSScroller) { clear() }
            return event
        }
    }

    private func hit(_ event: NSEvent) -> NSView? {
        guard let content = window?.contentView else { return nil }
        return content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
    }

    /// What one click at `point` picks: a place, a word, a block.
    private func whole(at point: CGPoint) -> (low: AnswerSpot, high: AnswerSpot)? {
        let pieces = found()
        guard unit > 1, let span = pieces.span(at: point) else { return pieces.spot(at: point).map { ($0, $0) } }
        let copy = pieces[span].copy
        let range = unit == 2 ? copy.word(at: pieces[span].under(point)) : NSRange(location: 0, length: copy.length)
        return (AnswerSpot(span: span, offset: range.location), AnswerSpot(span: span, offset: NSMaxRange(range)))
    }

    private func extend(to point: CGPoint) {
        guard let anchor, let here = whole(at: point) else { return }
        pick((min(anchor.low, here.low), max(anchor.high, here.high)))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        unit = min(max(1, event.clickCount), 3)
        if event.modifierFlags.contains(.shift), anchor != nil {
            pressed = (point, nil)
            return extend(to: point)
        }
        pressed = (point, unit == 1 ? link(at: point) : nil)
        anchor = whole(at: point)
        pick(anchor)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        // A press that shakes is still a press, on a link above all.
        if picked == nil, hypot(point.x - pressed.point.x, point.y - pressed.point.y) < 3 { return }
        self.pressed?.link = nil
        links.hover(nil)
        extend(to: point)
        if beyond(event.locationInWindow) == 0 { rest() } else { roll() }
    }

    override func mouseUp(with event: NSEvent) {
        rest()
        let link = pressed?.link
        pressed = nil
        if let link, picked == nil { openURL?(link) }
    }

    // MARK: scrolling on

    private var scroll: NSScrollView? {
        var view = enclosingScrollView
        while let here = view, (here.documentView?.frame.height ?? 0) <= here.contentView.bounds.height { view = here.enclosingScrollView }
        return view
    }

    /// How far the pointer is past the part of the scroll that shows: up is under 0.
    private func beyond(_ point: CGPoint) -> CGFloat {
        guard let scroll else { return 0 }
        let at = scroll.convert(point, from: nil)
        let down = scroll.isFlipped ? at.y : scroll.bounds.height - at.y
        return down < edges.top ? down - edges.top : max(0, down - (scroll.bounds.height - edges.bottom))
    }

    /// Held past an end, the words go on under a pointer that doesn't move.
    private func roll() {
        guard edge == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        edge = timer
    }

    private func step() {
        guard pressed != nil, let window, let scroll else { return rest() }
        let point = window.mouseLocationOutsideOfEventStream
        let past = beyond(point)
        guard past != 0 else { return rest() }
        let clip = scroll.contentView
        let by = max(1, min(24, abs(past) / 4)) * (past < 0 ? -1 : 1) * (clip.isFlipped ? 1 : -1)
        let to = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: by)).origin
        guard to != clip.bounds.origin else { return }
        clip.scroll(to: to)
        scroll.reflectScrolledClipView(clip)
        extend(to: convert(point, from: nil))
    }

    private func rest() {
        edge?.invalidate()
        edge = nil
    }

    /// A formula wider than the column slides sideways, and the wheel over
    /// it comes here: the words over this view take nothing.
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let strip = strip(at: event.locationInWindow) { return strip.scrollWheel(with: event) }
        super.scrollWheel(with: event)
    }

    func strip(at point: CGPoint) -> NSScrollView? {
        guard let page = enclosingScrollView?.documentView ?? window?.contentView else { return nil }
        func search(_ view: NSView) -> NSScrollView? {
            for child in view.subviews where child.convert(child.bounds, to: nil).contains(point) {
                if let found = child as? NSScrollView, (found.documentView?.frame.width ?? 0) > found.contentView.bounds.width + 0.5 { return found }
                if let found = search(child) { return found }
            }
            return nil
        }
        return search(page)
    }

    // MARK: links

    private func link(at point: CGPoint) -> URL? { links.at(point) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { point(event) }
    override func cursorUpdate(with event: NSEvent) { point(event) }
    override func mouseExited(with event: NSEvent) { links.hover(nil) }

    /// The pointer over the words, unless something stands over them.
    private func point(_ event: NSEvent) {
        guard hit(event) === self else { return links.hover(nil) }
        let point = convert(event.locationInWindow, from: nil)
        links.hover(point)
        (links.on == nil ? NSCursor.iBeam : .pointingHand).set()
    }

    // MARK: drawing

    override func layout() {
        super.layout()
        draw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        draw()
    }

    private func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let picked else { return wash.path = nil }
        let pieces = found(), path = CGMutablePath()
        for part in pieces.parts(picked.low, picked.high) { path.addRects(pieces[part.span].rects(part.range)) }
        wash.frame = bounds
        wash.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let key = window?.isKeyWindow != false
            wash.fillColor = (key ? NSColor.selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor).cgColor
        }
    }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let new { NotificationCenter.default.addObserver(self, selector: #selector(keyed), name: name, object: new) }
        }
        if new == nil {
            rest()
            links.hover(nil)
            clear()
        }
    }

    @objc private func keyed() { if picked != nil { draw() } }

    // MARK: the keyboard and the menu

    override func resignFirstResponder() -> Bool {
        clear()
        return super.resignFirstResponder()
    }

    /// Escape lets the words go, before it puts the chat away.
    static func escape(in window: NSWindow?) -> Bool {
        guard let current, current.window === window, window?.firstResponder === current else { return false }
        current.clear()
        return true
    }

    @objc func copy(_ sender: Any?) {
        guard picked != nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(words, forType: .string)
    }

    override func selectAll(_ sender: Any?) {
        let pieces = found()
        guard let last = pieces.last else { return }
        anchor = (AnswerSpot(span: 0, offset: 0), AnswerSpot(span: 0, offset: 0))
        pick((AnswerSpot(span: 0, offset: 0), AnswerSpot(span: pieces.count - 1, offset: last.copy.length)))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectAll(_:)): return !found().isEmpty
        default: return picked != nil
        }
    }

    /// With words picked, what any selected text has; without, the
    /// answer's own menu (ChatAnswerMenu), over the view this one is in.
    override func menu(for event: NSEvent) -> NSMenu? {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return super.menu(for: event) }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        let line = words.replacingOccurrences(of: "\n", with: " ")
        add("Look Up \u{201C}\(line.count > 24 ? line.prefix(24) + "\u{2026}" : line)\u{201D}", #selector(lookUp(_:)))
        if let engine = NativeTextSearch.engine(for: window) { add("Search with \(engine)", #selector(search(_:))) }
        menu.addItem(.separator())
        add("Copy", #selector(copy(_:)))
        return menu
    }

    @objc private func lookUp(_ sender: Any?) {
        guard let picked, let part = found().parts(picked.low, picked.high).first, let rect = pieces[part.span].rects(part.range).first else { return }
        showDefinition(for: NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 13.5)]), at: NSPoint(x: rect.minX, y: rect.maxY - 4))
    }

    @objc private func search(_ sender: Any?) {
        NativeTextSearch.shared.openSearch(words.trimmingCharacters(in: .whitespacesAndNewlines), from: window)
    }

    override func validRequestor(forSendType send: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if send == .string, returnType == nil, picked != nil { return self }
        return super.validRequestor(forSendType: send, returnType: returnType)
    }

    func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard picked != nil else { return false }
        board.clearContents()
        return board.setString(words, forType: .string)
    }

    func readSelection(from board: NSPasteboard) -> Bool { false }
}
