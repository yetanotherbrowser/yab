import AppKit
import SwiftUI

/// Dia-inspired search from the sidebar foot, using Yab's searchable menu
/// panels and row styling.
@MainActor
enum SidebarSearchMenu {
    static let key = "sidebar.search.enabled"
    static let anchorID = "yab.sidebar-search"
    static let fallbackAnchorID = "yab.sidebar-search-fallback"
    static weak var shown: NSMenu?
    static let visibleTabs = 4
    static let visibleClosed = 4
    static let visibleHistory = 20

    static func make(_ browser: Browser) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let recent = browser.tabs
            .filter { $0.id == browser.activeID || !Switcher.agents($0) }
            .sorted { ($0.id == browser.activeID ? Date.distantFuture : $0.touched) > ($1.id == browser.activeID ? Date.distantFuture : $1.touched) }
        if !recent.isEmpty {
            menu.addItem(heading("Open Tabs"))
            for tab in recent.prefix(visibleTabs) {
                menu.addItem(tabLine(tab, browser: browser))
            }
            if recent.count > visibleTabs {
                menu.addItem(submenu("Show More", mark: "ellipsis") {
                    recent.dropFirst(visibleTabs).map { tabLine($0, browser: browser) }
                })
            }
        }
        let closed = browser.recentlyClosed
        if !closed.isEmpty {
            if !recent.isEmpty { menu.addItem(.separator()) }
            menu.addItem(heading("Recently Closed"))
            for item in closed.prefix(visibleClosed) {
                menu.addItem(closedLine(item, browser: browser))
            }
            if closed.count > visibleClosed {
                menu.addItem(submenu("Show More", mark: "ellipsis") {
                    closed.dropFirst(visibleClosed).map { closedLine($0, browser: browser) }
                })
            }
        }
        menu.addItem(.separator())
        menu.addItem(submenu("Chats", mark: "bubble.left") {
            let chats = Chats.shared.all.filter { $0.archived != true }
                .sorted { $0.updated > $1.updated }
            var rows = chats.prefix(20).map { chatLine($0, browser: browser) }
            if chats.count > 20 {
                rows.append(submenu("Show More", mark: "ellipsis") {
                    chats.dropFirst(20).map { chatLine($0, browser: browser) }
                })
            }
            return rows
        })
        let history = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        MenuMark.put("clock", on: history)
        history.submenu = HistoryMenu(browser)
        if let keys = Keymap.shared.keys(.history) { setShortcut(keys, on: history) }
        menu.addItem(history)
        let bookmarks = bookmarksMenu(browser.bookmarks.roots, browser: browser, title: "Bookmarks")
        if let keys = Keymap.shared.keys(.bookmarks) { setShortcut(keys, on: bookmarks) }
        menu.addItem(bookmarks)
        menu.addItem(.separator())
        for item in FootPlusMenu.make(browser).items where !item.isSeparatorItem {
            if item.title == "Split View" { item.title = "New Split" }
            menu.addItem(item)
            if item.title == "New Folder" {
                menu.addItem(submenu("New Live Folder", mark: "yab.folder.refresh") {
                    if browser.prefs.usesLiveFolders {
                        return LiveSource.all
                            .filter { LiveGitService.of($0.id) == nil && $0.id != "feed" && $0.id != "github.search" }
                            .map { source in
                                line(source.title, mark: "yab.folder.refresh") {
                                    browser.folderBook.unfoldSpace()
                                    LiveFolders.shared.make(source.id, in: browser)
                                }
                            }
                    }
                    return [line("Turn On Live Folders…", mark: "yab.folder.refresh") {
                        SettingsWindow.shared.show(.liveFolders, for: browser)
                    }]
                })
                menu.addItem(.separator())
            }
            if item.title == "New Boost…" { menu.addItem(.separator()) }
        }
        return menu
    }

    static func present(_ browser: Browser) -> Bool {
        guard let window = NSApp.keyWindow,
              let root = window.contentView,
              let anchor = descendant(of: root, id: anchorID)
                ?? descendant(of: root, id: fallbackAnchorID) else { return false }
        let frame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        ActionMenu.show(make(browser), in: window, at: NSPoint(x: frame.minX, y: frame.maxY + 4), up: true)
        return true
    }

    private static func descendant(of view: NSView, id: String) -> NSView? {
        if view.identifier?.rawValue == id { return view }
        for child in view.subviews {
            if let found = descendant(of: child, id: id) { return found }
        }
        return nil
    }

    private static func submenu(_ title: String, mark: String, rows: @escaping () -> [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        MenuMark.put(mark, on: item)
        item.submenu = FreshMenu(title, rows: rows)
        return item
    }

    private static func setShortcut(_ hotkey: Hotkey, on item: NSMenuItem) {
        item.keyEquivalent = hotkey.key.lowercased()
        item.keyEquivalentModifierMask = hotkey.flags
    }

    private static func historyRows(_ browser: Browser, limit: Int?) -> [NSMenuItem] {
        let visits = browser.history.visits(since: .distantPast)
            .filter { $0.count > 0 && ($0.url.hasPrefix("http://") || $0.url.hasPrefix("https://")) }
            .sorted { $0.last > $1.last }
        let shown = limit.map { Array(visits.prefix($0)) } ?? visits
        var rows: [NSMenuItem] = shown.compactMap { visit in
            guard let url = URL(string: visit.url) else { return nil }
            return pageLine(visit.title.isEmpty ? Address.pretty(url) : visit.title, url: url, mark: "clock") {
                browser.open(url, foreground: true)
            }
        }
        rows.append(.separator())
        rows.append(line("Search All History…", mark: "magnifyingglass") { browser.openPlace(.history) })
        return rows
    }

    private final class HistoryMenu: NSMenu, NSMenuDelegate, ActionMenuSearchContent {
        private let browser: Browser
        private var visits: [Visit]?

        init(_ browser: Browser) {
            self.browser = browser
            super.init(title: "History")
            autoenablesItems = false
            delegate = self
            items = historyRows(browser, limit: visibleHistory)
        }

        required init(coder: NSCoder) { fatalError() }

        func menuNeedsUpdate(_ menu: NSMenu) {
            items = historyRows(browser, limit: visibleHistory)
        }

        func searchItems(matching query: String) -> [NSMenuItem] {
            if visits == nil {
                visits = browser.history.visits(since: .distantPast)
                    .filter { $0.count > 0 && ($0.url.hasPrefix("http://") || $0.url.hasPrefix("https://")) }
                    .sorted { $0.last > $1.last }
            }
            let terms = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            guard !terms.isEmpty else { return [] }
            return (visits ?? []).compactMap { visit in
                let title = visit.title.isEmpty ? visit.url : visit.title
                let searchable = (title + " " + visit.url).lowercased()
                guard terms.allSatisfy(searchable.contains),
                      let url = URL(string: visit.url) else { return nil }
                return pageLine(title, url: url, mark: "clock") { self.browser.open(url, foreground: true) }
            }
        }
    }

    /// ActionMenu intentionally omits AppKit section headers. A disabled
    /// ordinary row keeps the groups visible in its custom panel.
    private static func heading(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.tag = ActionMenu.headingTag
        return item
    }

    private static func line(_ title: String, mark: String, act: @escaping () -> Void) -> NSMenuItem {
        let item = PageMenuItem(title, act: act)
        MenuMark.put(mark, on: item)
        return item
    }

    private static func tabLine(_ tab: Tab, browser: Browser) -> NSMenuItem {
        let title = tab.title.isEmpty ? tab.address.map(Address.pretty) ?? "New Tab" : tab.title
        let item = PageMenuItem(title) { browser.select(tab) }
        item.image = tab.displayIcon ?? MenuMark.image("globe")
        return item
    }

    private static func closedLine(_ closed: Browser.Closed, browser: Browser) -> NSMenuItem {
        switch closed {
        case .tab(let ghost):
            let item = pageLine(ghost.label, url: ghost.url, mark: "clock.arrow.circlepath") { browser.reopen(ghost) }
            item.image = Favicons.shared.cached(page: ghost.url) ?? item.image
            return item
        case .folder(let nest, let group):
            let item = line("\(nest.name.isEmpty ? "Folder" : nest.name) · \(group.count) tabs", mark: "folder") {
                browser.reopen(from: group[0])
            }
            item.image = Favicons.shared.cached(page: group[0].url) ?? item.image
            return item
        }
    }

    private static func chatLine(_ chat: Chat, browser: Browser) -> NSMenuItem {
        let item = PageMenuItem(chat.title.isEmpty ? "New chat" : chat.title) { browser.showChat(chat.id) }
        MenuMark.put("bubble.left", on: item)
        return item
    }

    private static func pageLine(_ title: String, url: URL, mark: String, act: @escaping () -> Void) -> NSMenuItem {
        let item = PageMenuItem(title, act: act)
        item.image = Favicons.shared.cached(page: url) ?? MenuMark.image(mark)
        item.toolTip = url.absoluteString // design: AppKit menu items only provide native pointer hints.
        return item
    }

    private static func bookmarksMenu(_ nodes: [Bookmark], browser: Browser, title: String,
                                      includeManage: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        MenuMark.put("bookmark", on: item)
        item.submenu = FreshMenu(title) {
            let rows = nodes.map { node in
                let label = BookmarkBar.label(node)
                if node.isFolder { return bookmarksMenu(node.children ?? [], browser: browser, title: label, includeManage: false) }
                guard let url = node.url.flatMap(URL.init(string:)) else { return line(label, mark: "bookmark") {} }
                let row = pageLine(label, url: url, mark: "bookmark") { browser.open(url, foreground: true) }
                row.image = node.savedIcon.map(MenuMark.picture) ?? row.image
                node.fetchIcon()
                return row
            }
            guard includeManage else { return rows }
            return rows + [.separator(), line("Manage Bookmarks…", mark: "bookmark") { browser.openPlace(.bookmarks) }]
        }
        return item
    }
}

struct SidebarSearchButton: View {
    let browser: Browser
    @State private var open = false
    @State private var hovering = false
    @State private var box = ViewBox()
    @State private var pressClosed: Date?
    @Environment(\.tone) private var tone

    var body: some View {
        Button { show() } label: {
            Symbol("magnifyingglass", size: 11, weight: .medium)
                .foregroundStyle(open || hovering ? Palette.ink : Palette.muted(on: tone))
                .frame(width: Door.side, height: Door.side)
                .contentShape(RoundedRectangle(cornerRadius: SideBar.radius, style: .continuous))
        }
        .buttonStyle(Door.Give())
        .focusable(false)
        .background(RoundedRectangle(cornerRadius: SideBar.radius, style: .continuous)
            .fill(open ? Palette.wash(on: tone) : (hovering ? Palette.hover(on: tone) : .clear)))
        .onHover { hovering = $0 }
        .keyTip(open ? "" : "Search", keys: Keymap.shared.text(.sidebarSearch), side: .right)
        .background { SidebarSearchAnchor(box: box, id: SidebarSearchMenu.anchorID) }
        .accessibilityLabel("Search tabs and history")
    }

    private func show() {
        if let at = pressClosed {
            pressClosed = nil
            if Date().timeIntervalSince(at) < 2 { return }
        }
        guard let view = box.view, let window = view.window else { return }
        open = true
        let menu = SidebarSearchMenu.make(browser)
        SidebarSearchMenu.shown = menu
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        ActionMenu.show(menu, in: window, at: NSPoint(x: frame.minX, y: frame.maxY + 4), up: true) {
            SidebarSearchMenu.shown = nil
            open = false
            pressClosed = NSEvent.pressedMouseButtons & 1 != 0 ? Date() : nil
        }
    }
}

struct SidebarSearchAnchor: NSViewRepresentable {
    let box: ViewBox?
    let id: String
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        box?.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box?.view = view }
}
