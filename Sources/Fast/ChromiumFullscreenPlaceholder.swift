import AppKit

/// What stays in the browser window while a Chromium page has the screen in
/// a window of its own (ChromiumFullscreen), as WebKit leaves its placeholder
/// behind for its own full screen: "Click to Exit Full Screen", and a click
/// anywhere on it gives the screen back.
///
/// Without it the stage held nothing and the window, its chrome stepped
/// aside for the page, was all black ground: back on that window's desktop,
/// or with the window brought up from the Dock, there was nothing to see and
/// nothing to click until the video's own Space was found again (#1214).
@MainActor
final class ChromiumFullscreenPlaceholder: NSView {
    static let words = "Click to Exit Full Screen"

    private let exit: () -> Void
    private let label = NSTextField(labelWithString: ChromiumFullscreenPlaceholder.words)

    init(frame: NSRect, exit: @escaping () -> Void) {
        self.exit = exit
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        autoresizingMask = [.width, .height]
        label.font = .systemFont(ofSize: 24, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.6)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Self.words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The window may still be behind: the first click is the one that counts.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { exit() }

    override func accessibilityPerformPress() -> Bool {
        exit()
        return true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
