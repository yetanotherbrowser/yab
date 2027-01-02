import AppKit
import SwiftUI
import Testing
@testable import Fast

/// With the column put away, the left door stays at the window edge when
/// the address bar is above the page. A right column keeps its door at the
/// address band's far edge, opposite where the column comes out.
@MainActor
@Suite(.serialized)
struct AddressBarColumnDoorTests {
    @Test(arguments: [false, true])
    func theHiddenColumnsDoorStandsOnTheColumnsSide(right: Bool) async throws {
        try await checkChrome(right: right, barOrigin: .zero)
    }

    @Test(arguments: [false, true], [false, true])
    func navigationFollowsBookmarksAndLeftDockedTools(toolsOnLeft: Bool, menuShown: Bool) async throws {
        let origin = CGPoint(x: toolsOnLeft ? 320 : 0, y: BookmarkBar.besideLights)
        try await checkChrome(right: false, barOrigin: origin,
                              menuDown: menuShown ? 24 : 0)
    }

    private func checkChrome(right: Bool, barOrigin: CGPoint, menuDown: CGFloat = 0) async throws {
        _ = NSApplication.shared
        let screen = try #require(TestScreen.screen)
        let browser = Browser(windowID: UUID())
        let prefs = browser.prefs
        let old = (prefs.addressBar, prefs.sidebar, prefs.sideShut, prefs.sideFlank, prefs.sidebarButton)
        prefs.addressBar = true
        prefs.sidebar = true
        prefs.sideShut = true
        prefs.sideFlank = right ? .right : .left
        prefs.sidebarButton = true
        let tab = Tab()
        tab.restore(url: URL(string: "https://example.test/path")!, title: "Example")
        browser.prepare(tab)
        browser.lay([tab])
        browser.activeID = tab.id
        browser.menuDown = menuDown
        let width: CGFloat = 800
        let barHeight = AddressBar.height(sidebar: true, carded: true)
        let height: CGFloat = 300
        // Use the real hosting boundary. A preference on AddressBar itself
        // would stay inside PeekSurface and the window would have no Helm.
        let bar = PeekSurface(browser: browser, front: true, corner: 0, padding: EdgeInsets()) {
            VStack(spacing: 0) {
                AddressBar(browser: browser, tab: tab, peek: browser.peek,
                           strip: false, height: barHeight, corner: 0)
                Color.clear
            }
        }
        .trackingAddressBar(for: tab.id, height: barHeight, motion: EmptyModifier())
        .padding(.leading, barOrigin.x)
        .padding(.top, barOrigin.y)
        .frame(width: width, height: height, alignment: .topLeading)
        let root: AnyView = right
            ? AnyView(bar)
            : AnyView(bar.overlayPreferenceValue(WindowAddressBarFrame.self) { anchor in
                GeometryReader { space in
                    SidebarWindowChrome(browser: browser, prefs: prefs, peek: browser.peek,
                                        addressBarFrame: anchor.map { space[$0] }, backdrop: nil)
                }
            })
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: CGRect(x: screen.frame.minX + 100, y: screen.frame.minY + 100,
                                                  width: width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            browser.dozing?.invalidate(); browser.stuck.timer?.invalidate(); browser.pressure?.cancel()
            tab.close()
            prefs.addressBar = old.0
            prefs.sidebar = old.1
            prefs.sideShut = old.2
            prefs.sideFlank = old.3
            prefs.sidebarButton = old.4
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
                Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            }
        }
        Bench.spots["column door"] = nil
        Bench.spots["sidebar helm"] = nil
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let door = try #require(Bench.spots["column door"])
        // In the band's first or last tenth, and nowhere near the middle.
        if right {
            #expect(door.minX > width * 0.9)
        } else {
            // The left door now belongs to fixed window chrome, not the
            // address band. Its position matches the sidebar header.
            #expect(door.minX < width * 0.1)
            let helm = try #require(Bench.spots["sidebar helm"])
            let start = max(door.maxX + Door.Size.band.gap, barOrigin.x + AddressBar.rim(barHeight))
            #expect(abs(helm.minX - start) < 0.5)
            #expect(abs(helm.midY - (barOrigin.y + barHeight / 2)) < 0.5)
            #expect(helm.minY >= menuDown)
        }
    }
}
