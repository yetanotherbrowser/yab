import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Fast

/// Actual TabMenu -> NSHostingMenu -> ActionMenuList, plus the composed
/// command-field offers. No menu opening, page materialization or account.
@MainActor @Suite(.serialized)
struct KeptPageMenuTests {
    init() throws {
        try #require(Store.testing && Store.world != nil && Store.settings !== UserDefaults.standard)
        _ = NSApplication.shared
    }

    private func withBrowser(bench: Bool = true, _ body: (Browser, (String) -> Fast.Tab) throws -> Void) rethrows {
        let keys = ["mail", "search.suggest", FieldRequest.key, "field.compact", MenuCommands.key, "shortcuts"]
        let saved = keys.map { Store.settings.object(forKey: $0) }
        let commands = FieldUnder.shared.commands
        let foldersBrowser = Folders.shared.browser
        defer {
            FieldUnder.shared.commands = commands
            Folders.shared.browser = foldersBrowser
            for (key, value) in zip(keys, saved) {
                if let value { Store.settings.set(value, forKey: key) }
                else { Store.settings.removeObject(forKey: key) }
            }
            Keymap.shared.adoptStored()
        }
        Store.settings.set(false, forKey: "mail")
        Store.settings.set(false, forKey: "search.suggest")
        Store.settings.set(false, forKey: FieldRequest.key)
        Store.settings.set(true, forKey: "field.compact")
        Store.settings.set(true, forKey: MenuCommands.key)
        Store.settings.set([String: String](), forKey: "shortcuts")
        Keymap.shared.adoptStored()
        FieldUnder.shared.commands = true
        let id = UUID(), browser = Browser(windowID: id)
        browser.lookForMailSignInLink = {}
        browser.dropSpare()
        browser.history = History([])
        var made: [Fast.Tab] = []
        func page(_ path: String) -> Fast.Tab {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            let tab = Fast.Tab(bench: bench, configuration: configuration)
            tab.restore(url: URL(string: "https://kept-menu.fixture.invalid/" + path)!, title: "Owned menu page")
            browser.prepare(tab)
            made.append(tab)
            return tab
        }
        defer {
            browser.cancelTabEdit()
            for tab in made where !tab.gone { tab.close() }
            browser.letGo()
            browser.dropSpare()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
            for prefix in ["session", "spaces"] {
                try? FileManager.default.removeItem(at: Store.file("\(prefix)-window-\(id.uuidString).json"))
            }
        }
        try body(browser, page)
        #expect(made.allSatisfy { $0.builtPage == nil && !$0.store.isPersistent })
    }

    private func list(_ tab: Fast.Tab, in browser: Browser) -> ActionMenuList {
        ActionMenuList(menu: NSHostingMenu(rootView: TabMenu(browser: browser, tab: tab, close: {})), falls: true)
    }

    private func destinations(_ tab: Fast.Tab, in browser: Browser) throws -> NSMenu {
        let move = try #require(list(tab, in: browser).lines.first { $0.title == "Move to" }?.submenu)
        move.update()
        let folders = try #require(move.items.first { $0.title == "Folder" }?.submenu)
        folders.update()
        return folders
    }

    @Test func pickedTabsCanJoinAnExistingFolderWithoutMovingItsOwnMembers() throws {
        try withBrowser(bench: false) { browser, page in
            let outer = Nest(name: "Research"), papers = Nest(name: "Papers")
            papers.parent = outer
            let first = page("first"), second = page("second"), a = page("a"), b = page("b")
            for tab in [first, second] { tab.kept = true; tab.nest = papers }
            browser.lay([first, second, a, b])
            browser.activeID = first.id
            browser.extend(to: second)
            let same = try destinations(first, in: browser)
            let name = NestMove.indented(papers)
            #expect(same.items.first { $0.title == name }?.isEnabled == false)
            #expect(!MenuCommands.targets(.moveToFolder, in: browser).contains { $0.id.hasSuffix(papers.id.uuidString) })

            browser.activeID = a.id
            browser.extend(to: b)
            let menu = try destinations(b, in: browser)
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Research", name, "New Folder with 2 Tabs"])
            let index = try #require(menu.items.firstIndex { $0.title == name && $0.isEnabled })
            let hand = Browser.pretendHand
            defer { Browser.pretendHand = hand }
            Browser.pretendHand = true
            menu.performActionForItem(at: index)
            #expect(browser.tabs.map(\.id) == [first, second, a, b].map(\.id))
            #expect([a, b].allSatisfy { $0.kept && $0.nest === papers })
            #expect(browser.undoWindow())
            #expect([a, b].allSatisfy { !$0.kept && $0.nest == nil })
        }
    }

    @Test func pickedTabsUseTheSameTodayFoldersInTheMenuAndField() throws {
        try withBrowser(bench: false) { browser, page in
            let today = Nest(name: "Weekend reading"), search = Nest(name: "Search"), live = Nest(name: "Pulls")
            today.ordinaryToday = true
            search.search = "example"
            live.live = Live(source: "github.pulls", host: "github.com", show: LiveGitHub.shownAtFirst)
            let feed = page("feed"), a = page("a"), b = page("b"), existing = page("existing"), result = page("result")
            feed.kept = true; feed.nest = live
            a.kept = true
            existing.nest = today
            result.nest = search
            browser.lay([feed, a, b, existing, result])
            browser.activeID = a.id
            let single = try destinations(a, in: browser)
            #expect(single.items.contains { $0.title == "Pulls" && $0.isEnabled })
            browser.extend(to: b)
            let menu = try destinations(b, in: browser)
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["Pulls", "Weekend reading", "New Folder with 2 Tabs"])
            let targets = MenuCommands.targets(.moveToFolder, in: browser)
            #expect(targets.map(\.title) == ["Move Tabs to Folder Pulls", "Move Tabs to Folder Weekend reading"])
            let target = try #require(targets.first { $0.id.hasSuffix(today.id.uuidString) })
            browser.replaceTyped(target.title)
            #expect(browser.offers.first?.menuTargetID == target.id)
            #expect(MenuCommands.runTarget(target.id, in: browser))
            #expect([a, b].allSatisfy { !$0.kept && $0.nest === today })
            #expect(browser.tabs.filter { $0.nest === today }.map(\.id) == [existing, a, b].map(\.id))
            #expect(!MenuCommands.runTarget(target.id, in: browser))
        }
    }

    @Test func pickedTabsJoinATodayFolderAfterItsLastChild() throws {
        try withBrowser(bench: false) { browser, page in
            let outer = Nest(name: "Reading"), child = Nest(name: "Papers")
            outer.ordinaryToday = true
            child.ordinaryToday = true
            child.parent = outer
            let direct = page("direct"), nested = page("nested"), loose = page("loose")
            let a = page("a"), b = page("b")
            direct.nest = outer
            nested.nest = child
            browser.lay([direct, nested, loose, a, b])
            browser.activeID = a.id
            browser.extend(to: b)
            let menu = try destinations(b, in: browser)
            let index = try #require(menu.items.firstIndex { $0.title == outer.name && $0.isEnabled })
            menu.performActionForItem(at: index)
            #expect(browser.tabs.map(\.id) == [direct, nested, a, b, loose].map(\.id))
            #expect(nested.nest === child && child.parent === outer && loose.nest == nil)
            #expect([a, b].allSatisfy { !$0.kept && $0.nest === outer })
        }
    }

    @Test func movingOneHalfToATodayFolderFromTheFieldCarriesItsPartner() throws {
        try withBrowser(bench: false) { browser, page in
            let today = Nest(name: "Reading")
            today.ordinaryToday = true
            let left = page("left"), right = page("right"), existing = page("existing"), loose = page("loose")
            left.kept = true
            right.kept = true
            existing.nest = today
            browser.lay([left, right, existing, loose])
            browser.activeID = right.id
            let pair = Pair(first: left.id, second: right.id, share: 0.6)
            browser.pairs = [pair]
            #expect(browser.chosen.map(\.id) == [right.id])
            let target = try #require(MenuCommands.targets(.moveToFolder, in: browser).first { $0.id.hasSuffix(today.id.uuidString) })
            #expect(MenuCommands.runTarget(target.id, in: browser))
            #expect(browser.pairs == [pair])
            #expect(browser.tabs.map(\.id) == [existing, left, right, loose].map(\.id))
            #expect([left, right].allSatisfy { !$0.kept && $0.nest === today })
        }
    }

    @Test func filingAMixedSelectionLeavesBlankTabsAndExistingMembersAlone() throws {
        try withBrowser(bench: false) { browser, page in
            let today = Nest(name: "Reading")
            today.fleeting = true
            let first = page("first"), second = page("second"), incoming = page("incoming")
            first.nest = today; second.nest = today
            let blank = Fast.Tab()
            defer { blank.close() }
            browser.lay([first, second, blank, incoming])
            browser.activeID = first.id
            browser.extend(to: incoming)
            let target = try #require(MenuCommands.targets(.moveToFolder, in: browser).first { $0.id.hasSuffix(today.id.uuidString) })
            #expect(MenuCommands.runTarget(target.id, in: browser))
            #expect(blank.nest == nil && !blank.kept)
            #expect(browser.tabs.map(\.id) == [first, second, incoming, blank].map(\.id))
            #expect(incoming.nest === today)
        }
    }

    private func editMenu(_ tab: Fast.Tab, in browser: Browser) throws -> NSMenu {
        let menu = list(tab, in: browser)
        return try #require(menu.lines.first { $0.title == (tab.pin == nil ? "Edit Kept Page" : "Edit Pinned Page") }?.submenu)
    }

    @Test(arguments: [false, true])
    func theExistingHomeSubmenuIsVisibleImmediatelyAfterRename(pinned: Bool) throws {
        try withBrowser { browser, page in
            let tab = page("home"), current = page("current")
            if pinned { tab.pin = "K" } else { tab.kept = true }
            browser.lay([tab, current])
            browser.activeID = current.id
            let menu = list(tab, in: browser)
            let title = pinned ? "Edit Pinned Page" : "Edit Kept Page"
            let rename = try #require(menu.lines.firstIndex { $0.title == "Rename…" })
            let home = try #require(menu.lines.firstIndex { $0.title == title })
            #expect(home == rename + 1)
            #expect(menu.lines.filter { $0.title == title }.count == 1)
            #expect(menu.lines[home].image === MenuMark.image("yab.page.pen"))
            let submenu = try #require(menu.lines[home].submenu)
            submenu.update()
            let replacement = pinned ? "Replace Pinned Address with Current" : "Replace Kept Address with Current"
            #expect(submenu.items.map(\.title) == [replacement, "Edit…"])
            #expect(submenu.items.first?.isEnabled == false)
            #expect(browser.activeID == current.id && tab.asleep && tab.builtPage == nil)
            menu.modifiers(.option)
            #expect(menu.lines.filter { $0.title == title }.count == 1)
            menu.query = title
            #expect(menu.lines.filter { $0.title == title }.count == 1)
            #expect(browser.activeID == current.id && tab.builtPage == nil)
        }
    }

    @Test func normalMultipleAndSplitMenusDoNotGainASinglePageEditor() throws {
        try withBrowser { browser, page in
            let a = page("a"), b = page("b")
            browser.lay([a, b]); browser.activeID = a.id
            @MainActor func noEditor(_ menu: ActionMenuList) {
                #expect(!menu.lines.contains { $0.title == "Edit Kept Page" || $0.title == "Edit Pinned Page" })
            }
            noEditor(list(a, in: browser))
            a.kept = true; b.kept = true
            browser.pickAll()
            try #require(browser.several)
            noEditor(list(a, in: browser))
            browser.pairs = [Pair(first: a.id, second: b.id)]
            noEditor(list(a, in: browser))
        }
    }

    @Test(arguments: [false, true])
    func actualEditHandlerKeepsCancelAndReturnHomeSemantics(pinned: Bool) throws {
        try withBrowser { browser, page in
            let tab = page("away")
            if pinned { tab.pin = "K" } else { tab.kept = true }
            let home = URL(string: "https://kept-menu.fixture.invalid/home")!
            tab.home = home
            browser.lay([tab]); browser.activeID = tab.id
            let submenu = try editMenu(tab, in: browser)
            submenu.update()
            #expect(submenu.items.first?.isEnabled == true)
            let edit = try #require(submenu.items.firstIndex { $0.title == "Edit…" })
            submenu.performActionForItem(at: edit)
            #expect(browser.editingTab == tab.id && browser.editingHome && browser.tabDraft == home.absoluteString)
            browser.tabDraft = "https://kept-menu.fixture.invalid/cancelled"
            browser.cancelTabEdit()
            #expect(tab.home == home && browser.editingTab == nil && !browser.editingHome)
            submenu.performActionForItem(at: edit)
            let newHome = URL(string: "https://kept-menu.fixture.invalid/new-home")!
            browser.tabDraft = newHome.absoluteString
            browser.commitTabEdit()
            #expect(tab.home == newHome && browser.editingTab == nil && !browser.editingHome)
            #expect(tab.address?.path == "/away" && browser.activeID == tab.id)
            #expect(tab.pin == (pinned ? "K" : nil) && tab.kept == !pinned)
        }
    }

    @Test(arguments: [false, true])
    func exactVisibleMenuNameLeadsComposedHistoryAndSuggestionsAndActions(pinned: Bool) throws {
        try withBrowser { browser, page in
            let tab = page("home")
            if pinned { tab.pin = "K" } else { tab.kept = true }
            browser.lay([tab]); browser.activeID = tab.id
            let words = pinned ? "Edit Pinned Page" : "Edit Kept Page"
            browser.history = History([Visit(url: "https://history.fixture.invalid/menu", key: "history.fixture.invalid/menu",
                                             title: words + " tutorial", count: 5, last: Date())])
            browser.replaceTyped(words)
            try #require(browser.offers.contains { $0.kind == .visited })
            #expect(browser.offers.first?.kind == .command(.editPinnedURL))
            #expect(browser.ending == nil)
            let suggested = Suggestion(key: words + " tutorial", title: "", url: URL(string: "https://search.fixture.invalid/"), kind: .suggested)
            let merged = SearchSuggestions.merge([suggested], into: browser.offers, lead: 0)
            #expect(merged.list.contains { $0.kind == .suggested })
            #expect(merged.list.first?.kind == .command(.editPinnedURL))
            browser.replaceTyped("")
            try #require(browser.enterActions())
            #expect(browser.offers.contains { $0.kind == .command(.editPinnedURL) })
            browser.replaceTyped(words)
            #expect(browser.offers.first?.kind == .command(.editPinnedURL))
            Command.editPinnedURL.run(in: browser)
            #expect(browser.editingTab == tab.id && browser.editingHome)
            browser.cancelTabEdit()
            tab.pin = nil; tab.kept = false
            browser.guessAgain()
            #expect(!Command.editPinnedURL.available(in: browser))
            #expect(!browser.offers.contains { $0.kind == .command(.editPinnedURL) })
        }
    }

    @Test func neighboringRenameKeepsItsRemappedKeyInNativeMenuAndCommandField() throws {
        try withBrowser { browser, page in
            let tab = page("home")
            tab.kept = true
            browser.lay([tab]); browser.activeID = tab.id
            let key = Hotkey("y", [.control, .option, .command])
            Keymap.shared.set(key, for: .rename)
            let menu = list(tab, in: browser)
            let rename = try #require(menu.lines.first { $0.title == "Rename…" })
            #expect(rename.keys == key.text)
            #expect(Command.renameTab.keys == key.text)
            browser.replaceTyped("Rename Tab")
            let offer = try #require(browser.offers.first { $0.kind == .command(.renameTab) })
            #expect(offer.title == key.text)
            // Address editing already has no catalog shortcut; exposing its
            // existing submenu must not borrow Rename's or create one.
            #expect(Command.editPinnedURL.keys.isEmpty)
            #expect(menu.lines.first { $0.title == "Edit Kept Page" }?.keys.isEmpty == true)
        }
    }
}
