import AppKit
import Combine
import SwiftUI
import Testing
@testable import Fast

// A watched property's publisher (Observed.swift): the value now when a
// view starts to follow it, then each new one, and nothing for a view that
// only drew again.
@MainActor
private final class Shelf: Relaying {
    let relay = ChangeRelay<Shelf>()
    var books = 0 {
        willSet { relay.send(\.books, newValue) }
    }
}

private final class Handed {
    var values: [Int] = []
}

/// Draws again after a value it is handed, as a page that reloads does:
/// a few times only, so being handed it at every draw ends.
private struct Reader: View {
    let shelf: Shelf
    let handed: Handed
    @State private var drawn = 0

    var body: some View {
        Text("\(drawn)")
            .onReceive(shelf.changes(\.books)) { books in
                handed.values.append(books)
                if drawn < 3 { drawn += 1 }
            }
    }
}

@MainActor
struct ChangeRelayTests {
    /// Long enough for the view to draw what it was handed.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test func aViewThatDrawsAgainIsNotHandedTheValueAgain() async throws {
        _ = NSApplication.shared
        let shelf = Shelf()
        let handed = Handed()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Reader(shelf: shelf, handed: handed))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }

        try await settle()
        #expect(handed.values == [0])

        shelf.books = 3
        try await settle()
        #expect(handed.values == [0, 3])
    }

    @Test func eachFollowerStartsWithTheValueNow() {
        let shelf = Shelf()
        shelf.books = 2
        var first: [Int] = [], second: [Int] = []
        let one = shelf.changes(\.books).sink { first.append($0) }
        shelf.books = 5
        let two = shelf.changes(\.books).sink { second.append($0) }
        shelf.books = 7
        #expect(first == [2, 5, 7])
        #expect(second == [5, 7])
        one.cancel()
        two.cancel()
    }
}
