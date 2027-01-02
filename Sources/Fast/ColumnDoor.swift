import AppKit
import SwiftUI

// The column's own door, Arc's sidebar mark (feedback #250, #287): right
// after the lights, a door like back, forward and reload, doing what ⌘S
// does. The same mark in the card the column comes out over the page as,
// where it puts the column back, as Arc's does. With the column on the
// right it stands at the outer edge, the mark's pane on that side.
//
// The row it stands in folds as the column narrows, as Arc's does: reload
// and this door go into "⋯" beside back and forward. Where it folds is
// worked out from the doors' own sizes (ColumnHead.fit), never written
// down as a width. Reading mode has no door in this row.

/// The column header's row: where its doors stand, and which of them fit.
@MainActor
enum ColumnHead {
    /// How much of the row's doors fit beside the lights.
    enum Fit: Equatable {
        /// Back, forward, reload and the column's door.
        case full
        /// Back, forward and "⋯", which holds reload and the column's door.
        case fold
    }

    /// Arc's distance from the green light's center to its sidebar door's
    /// (measured 2026-10-21: 26.8).
    static let fromGreen: CGFloat = 27
    /// The green light's center, from the column's edge: the lights start
    /// Lights.first in (SideBar's header) and run Lights.run, the last
    /// one's center a radius from its end.
    static let green: CGFloat = Lights.first + Lights.run - 2 * Lights.lead
    /// The door's leading edge, from the column's edge: 78 at 30 a door,
    /// 79 at Compact's 28.
    static func doorX(_ size: Door.Size = .header) -> CGFloat {
        green + fromGreen - size.side / 2
    }

    /// First free position after the fixed window controls, in window coordinates.
    static func helmStart(showSidebarButton: Bool) -> CGFloat {
        let end = showSidebarButton ? doorX() + Door.Size.header.side : SideBar.margin + Metrics.sideLights
        return end + Door.Size.band.gap
    }

    /// The narrowest column with everything in the row: the lights, the
    /// door, a gap, back, forward and reload, and the margin. With the
    /// column on the right the lights are over the page (HeadBand) and the
    /// door at the far end: the margin, the three, a gap, the door, the
    /// margin. 218 and 148, Compact 211 and 140.
    static func full(right: Bool, size: Door.Size = .header, margin: CGFloat = SideBar.margin, showSidebarButton: Bool = true) -> CGFloat {
        if !showSidebarButton { return margin + (right ? 0 : Metrics.sideLights) + size.helm + margin }
        return right ? margin + size.helm + size.gap + size.side + margin
              : doorX(size) + size.side + size.gap + size.helm + margin
    }

    /// The doors' size in the row at this width: the header's, or, in a
    /// column too narrow for even its folded row, Arc's own at its
    /// narrowest: 26 a door and 28 from one door's center to the next
    /// (Arc's 164 pt sidebar, 2026-10-24: back, forward and "⋯" centered
    /// 88, 116 and 144 from the window's edge), which fits the lights,
    /// back, forward and "⋯" at 164.
    static func doors(width: CGFloat, right: Bool, margin: CGFloat = SideBar.margin) -> Door.Size {
        let header = Door.Size.header
        if right || width >= margin + Metrics.sideLights + header.helm + margin { return header }
        return .tight
    }

    /// What the row holds at this width. On the right, everything fits at
    /// the column's narrowest.
    static func fit(width: CGFloat, right: Bool, size: Door.Size = .header, margin: CGFloat = SideBar.margin, showSidebarButton: Bool = true) -> Fit {
        if width >= full(right: right, size: size, margin: margin, showSidebarButton: showSidebarButton) { return .full }
        return .fold
    }
}

/// The sidebar mark: puts the column away, as ⌘S does; in the card,
/// brings it back.
struct ColumnDoor: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences

    /// Its tip waits as long as a Mac's own, longer than the doors pressed
    /// all day: it is found once and then left to ⌘S.
    static let tipWait: TimeInterval = 0.7

    /// The mark, its pane on the column's side.
    static func mark(_ flank: Flank) -> String { flank == .right ? "sidebar.right" : "sidebar.left" }

    var body: some View {
        let shut = prefs.sideShut
        let title = browser.columnTitle
        Door(icon: Self.mark(browser.flank), help: title, shortcut: title, tipWait: Self.tipWait) {
            browser.toggleColumn()
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(shut ? .isSelected : [])
        .benchSpot("column door")
    }
}

/// The left sidebar's lights and its open/close door live at the window's
/// leading edge when the address bar is above the page. Keeping them in the
/// window layer lets the column slide away without taking its controls with
/// it. The sidebar's own copy is hidden in this mode.
struct SidebarWindowChrome: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject var peek: SidePeek
    let addressBarFrame: CGRect?
    let backdrop: NSColor?
    @Environment(\.colorScheme) private var scheme

    private var splitLeadTab: Tab? {
        guard browser.splitShown, let id = browser.stagePair?.first else { return nil }
        return browser.tabs.first { $0.id == id }
    }

    private var toneTab: Tab? { splitLeadTab ?? browser.active }
    private var columnTone: Tone? {
        ColumnRoot.chromeTone(browser: browser, prefs: prefs, scheme: scheme, floating: prefs.sideShut && peek.card)
    }

    /// Match the address bar's site, developer page, and private page tones.
    private func barTone(_ tab: Tab, _ tone: Tone?) -> Tone? {
        (tab.isDev ? backdrop.map { Tone($0) } : nil)
            ?? tone ?? (tab.shy ? Tone(NSColor(white: 0.085, alpha: 1)) : nil)
    }

    @ViewBuilder
    private var sidebarDoor: some View {
        if prefs.sidebarButton {
            if !prefs.sideShut || peek.out {
                ColumnDoor(browser: browser, prefs: prefs)
                    .environment(\.doorSize, .header)
                    .toned(columnTone)
                    .padding(.leading, ColumnHead.doorX() - SideBar.margin - Metrics.sideLights)
            } else if browser.barShown, let tab = toneTab {
                Toned(tab: tab) { tone in
                    ColumnDoor(browser: browser, prefs: prefs)
                        .environment(\.doorSize, .header)
                        .toned(barTone(tab, tone))
                }
                .padding(.leading, ColumnHead.doorX() - SideBar.margin - Metrics.sideLights)
            } else {
                ColumnDoor(browser: browser, prefs: prefs)
                    .environment(\.doorSize, .header)
                    .padding(.leading, ColumnHead.doorX() - SideBar.margin - Metrics.sideLights)
            }
        }
    }

    private func trackedHelm(tab: Tab?, tone: Tone?, frame: CGRect) -> some View {
        // The anchor is in window coordinates. The header already clears the menu.
        let top = max(0, frame.minY - browser.menuDown)
        return Helm(browser: browser, tab: browser.splitShown ? tab : nil, reads: false, still: true)
            .environment(\.doorSize, .band)
            .toned(tone)
            .frame(height: frame.height, alignment: .center)
            .benchSpot("sidebar helm")
            .modifier(SidebarHelmTrack(
                originX: frame.minX,
                originY: top,
                stop: ColumnHead.helmStart(showSidebarButton: prefs.sidebarButton),
                rim: AddressBar.rim(frame.height)
            ))
            .animation(Reshape.Pace.arrive.animation, value: browser.prefs.sideShut)
    }

    @ViewBuilder
    private var pageHelm: some View {
        if browser.barShown, prefs.sideShut, peek.out {
            // The floating card owns this row while it covers the page. Do
            // not wrap it in the page's Toned context: nil sidebar tones
            // must fall back to the sidebar's own appearance.
            trackedHelm(tab: toneTab, tone: columnTone,
                        frame: CGRect(x: 0, y: 0, width: prefs.sideWidth, height: Metrics.strip))
        } else if browser.barShown, let tab = toneTab, let frame = addressBarFrame {
            // Once the card leaves, the page regains the row's color.
            Toned(tab: tab) { tone in
                trackedHelm(tab: tab, tone: barTone(tab, tone), frame: frame)
            }
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                Lights(handle: true)
                    .frame(width: Lights.run)
                    .padding(.leading, Lights.first - Lights.lead - SideBar.margin)
                    .background(alignment: .leading) {
                        DragStrip()
                            .frame(width: Lights.first - Lights.lead)
                            .offset(x: -SideBar.margin)
                    }
                    .frame(width: Metrics.sideLights, alignment: .leading)
                    .opacity(browser.stillLights || browser.titleLights ? 0 : 1)
                    .allowsHitTesting(!browser.titleLights)

                sidebarDoor
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Metrics.strip, alignment: .topLeading)
            .padding(.leading, SideBar.margin)

            pageHelm
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: Metrics.strip, alignment: .topLeading)
        .padding(.top, browser.menuDown)
    }
}

/// The page's Helm stays in the window layer and follows the address bar's
/// leading edge as the sidebar changes width. Once that edge reaches the
/// fixed sidebar controls, the Helm stops there instead of crossing them.
private struct SidebarHelmTrack: GeometryEffect {
    var originX: CGFloat
    var originY: CGFloat
    let stop: CGFloat
    let rim: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(originX, originY) }
        set {
            originX = newValue.first
            originY = newValue.second
        }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let x = max(stop, originX + rim)
        return ProjectionTransform(CGAffineTransform(translationX: x, y: originY))
    }
}

/// "⋯" in reload's place, a narrow column's: reload or stop and the
/// column's door, in the Mac's own menu under it. A cross while it is
/// open, as Arc's.
struct HelmMore: View {
    let browser: Browser
    /// The page the doors are for, and whether they are a half's own.
    let tab: Tab?
    var own = false

    @State private var open = false
    @State private var box = ViewBox()

    /// The menu while it is up, for the bench to read and let go.
    static weak var shown: NSMenu?

    var body: some View {
        Door(icon: open ? "xmark" : "ellipsis", on: open, instant: true) { show() }
            .background(MoreAnchor(box: box))
            .accessibilityLabel("More")
            .benchSpot("column more")
    }

    private func show() {
        guard let view = box.view else { return }
        open = true
        let menu = Self.make(browser, tab: tab, own: own)
        // The searchable panel (ActionMenu.swift), hung under the door.
        Self.shown = menu
        ActionMenu.show(menu, under: view) {
            Self.shown = nil
            open = false
        }
    }

    static func make(_ browser: Browser, tab: Tab?, own: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func line(_ title: String, _ mark: String, keys action: Shortcut.Action, enabled: Bool = true, act: @escaping () -> Void) {
            let item = PageMenuItem(title, act: act)
            MenuMark.put(mark, on: item)
            if let hotkey = Keymap.shared.keys(action) { item.shortcut(hotkey) }
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let mine = own ? tab : nil
        if let tab, tab.loadingShown {
            line("Stop", "xmark", keys: .stopLoading) { browser.stop(tab) }
        } else {
            line("Reload", "arrow.clockwise", keys: .reload, enabled: tab.map { !$0.isBlank } ?? false) {
                browser.reload(mine)
            }
        }
        line(browser.columnTitle, ColumnDoor.mark(browser.flank), keys: .column) { browser.toggleColumn() }
        return menu
    }
}

/// A plain view under "⋯", for its menu to hang from.
private struct MoreAnchor: NSViewRepresentable {
    let box: ViewBox
    func makeNSView(context: Context) -> NSView { let view = NSView(); box.view = view; return view }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}
