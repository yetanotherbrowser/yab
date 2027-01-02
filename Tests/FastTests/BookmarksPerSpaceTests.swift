import Foundation
import SyncKit
import Testing
@testable import Fast

/// Settings › Appearance › Separate bookmarks bar in each space.
@MainActor @Suite(.serialized)
struct BookmarksPerSpaceTests {
    private func world(_ body: (Browser, UUID, UUID) throws -> Void) rethrows {
        #expect(Store.testing)
        guard Store.testing else { return }
        let id = UUID(), browser = Browser(windowID: id)
        let roots = browser.bookmarks.roots, spaces = Spaces.read()
        let keys = ["spaces", "bookmarks.perSpace", "bookmarks.bar"]
        let saved = keys.map { Store.settings.object(forKey: $0) }
        defer {
            browser.bookmarks.replaceAll(with: roots)
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            for tab in browser.everyTab { tab.close() }
            for space in browser.spaces where !spaces.contains(where: { $0.id == space.id }) { Session.erase(space: space.id) }
            Spaces.write(spaces)
            for (key, value) in zip(keys, saved) { Store.settings.set(value, forKey: key) }
            try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            Store.settings.removeObject(forKey: "window.\(id.uuidString).space")
        }
        browser.prefs.usesSpaces = true
        browser.prefs.bookmarksPerSpace = false
        browser.bookmarks.replaceAll(with: [])
        let first = browser.spaceID
        let second = browser.addSpace(named: "Second", ownSignIns: false, show: false)
        try body(browser, first, second)
    }

    private func page(_ name: String) -> Bookmark { .site(name, URL(string: "https://\(name.lowercased()).test/")!) }

    /// The page in front of a space, kept as Add This Page keeps it.
    private func keep(_ name: String, in browser: Browser) {
        let tab = Tab()
        tab.restore(url: URL(string: "https://\(name.lowercased()).test/")!, title: name)
        browser.prepare(tab)
        browser.lay([tab])
        browser.activeID = tab.id
        browser.bookmarkCurrent()
    }

    private func bar(_ browser: Browser, _ space: UUID) -> [String] {
        browser.switchSpace(to: space)
        return browser.barBookmarks(apart: browser.bookmarksApart).map(\.title)
    }

    @Test func offEverySpaceShowsTheSameBar() {
        world { browser, first, second in
            browser.bookmarks.replaceAll(with: [page("One")])
            browser.switchSpace(to: second)
            keep("Two", in: browser)
            #expect(bar(browser, first) == ["One", "Two"])
            #expect(bar(browser, second) == ["One", "Two"])
            #expect(browser.bookmarks.roots.allSatisfy { $0.space == nil })
        }
    }

    @Test func onEachSpaceKeepsItsOwnAndOffBringsThemTogether() {
        world { browser, first, second in
            browser.bookmarks.replaceAll(with: [page("One"), .folder("Work", [page("Inside")])])
            browser.setBookmarksPerSpace(true)
            #expect(bar(browser, first) == ["One", "Work"])
            #expect(bar(browser, second) == [])
            keep("Two", in: browser)
            #expect(bar(browser, second) == ["Two"])
            #expect(bar(browser, first) == ["One", "Work"])
            browser.setBookmarksPerSpace(false)
            #expect(bar(browser, first) == ["One", "Work", "Two"])
            #expect(bar(browser, second) == ["One", "Work", "Two"])
            // Back on, each is where it was.
            browser.setBookmarksPerSpace(true)
            #expect(bar(browser, second) == ["Two"])
        }
    }

    @Test func withSpacesOffThereIsOneBar() {
        world { browser, first, _ in
            browser.bookmarks.replaceAll(with: [page("One")])
            browser.setBookmarksPerSpace(true)
            browser.bookmarks.give(browser.bookmarks.roots[0].id, to: UUID())
            #expect(bar(browser, first) == [])
            browser.prefs.usesSpaces = false
            #expect(browser.barBookmarks(apart: browser.bookmarksApart).map(\.title) == ["One"])
        }
    }

    @Test func aPageKeptInOneSpaceIsStillToKeepInAnother() throws {
        try world { browser, first, second in
            let url = URL(string: "https://same.test/")!
            browser.setBookmarksPerSpace(true)
            keep("Same", in: browser)
            #expect(browser.keptBookmark(url) != nil)
            browser.switchSpace(to: second)
            #expect(browser.keptBookmark(url) == nil)
            keep("Same", in: browser)
            keep("Same", in: browser)
            #expect(browser.bookmarks.roots.count == 2)
            // The star takes out this space's, not the other's.
            let tab = try #require(browser.active)
            browser.toggleBookmark(tab)
            #expect(bar(browser, second) == [])
            #expect(bar(browser, first) == ["Same"])
        }
    }

    @Test func movedOutOfAFolderOrToAnotherSpaceItGoesToThatBar() throws {
        try world { browser, first, second in
            let inside = page("Inside"), work = Bookmark.folder("Work", [inside])
            browser.bookmarks.replaceAll(with: [work])
            browser.setBookmarksPerSpace(true)
            browser.switchSpace(to: second)
            browser.bookmarks.move(inside.id, into: nil)
            #expect(bar(browser, second) == [])
            #expect(bar(browser, first) == ["Work", "Inside"])
            let node = try #require(browser.bookmarks.node(inside.id))
            let move = try #require(browser.bookmarkActions(node).first { $0.id == "space." + second.uuidString })
            #expect(!browser.bookmarkActions(node).contains { $0.id == "space." + first.uuidString })
            move.run()
            #expect(bar(browser, second) == ["Inside"])
            #expect(bar(browser, first) == ["Work"])
        }
    }

    @Test func broughtInFoldersAndAgentsGoToTheSpaceAskedFor() {
        world { browser, first, second in
            browser.bookmarks.replaceAll(with: [page("One")])
            browser.setBookmarksPerSpace(true)
            browser.switchSpace(to: second)
            browser.bookmarks.take([page("Two")], from: "Per Space Test", space: browser.bookmarkOwner)
            _ = AgentBookmarks.add(["url": "https://three.test/", "title": "Three"], to: browser.bookmarks, space: browser.bookmarkOwner, bar: browser.bookmarkScope)
            #expect(bar(browser, second) == ["Per Space Test", "Three"])
            #expect(bar(browser, first) == ["One"])
        }
    }

    @Test func anAgentKeepsAPageAnotherSpaceHas() throws {
        try world { browser, first, second in
            let work = Bookmark.folder("Work", [page("Inside")])
            browser.bookmarks.replaceAll(with: [page("Same"), work])
            browser.setBookmarksPerSpace(true)
            browser.switchSpace(to: second)
            @MainActor func add(_ name: String, _ folder: String = "") -> String {
                AgentBookmarks.add(["url": "https://\(name).test/", "title": name.capitalized, "folder": folder], to: browser.bookmarks,
                                   space: browser.bookmarkOwner, bar: browser.bookmarkScope)["text"] as? String ?? ""
            }
            #expect(add("same").hasPrefix("Bookmarked"))
            #expect(add("same").hasPrefix("Already bookmarked"))
            // A folder by name is this bar's; by id, any bar's, whose pages count.
            #expect(add("inside", "Work").hasPrefix("Bookmarked"))
            #expect(bar(browser, second) == ["Same", "Work"])
            #expect(add("inside", work.id.uuidString).hasPrefix("Already bookmarked"))
            #expect(add("other", work.id.uuidString).hasPrefix("Bookmarked"))
            #expect(browser.bookmarks.node(work.id)?.children?.map(\.title) == ["Inside", "Other"])
            #expect(bar(browser, first) == ["Same", "Work"])
        }
    }

    /// The switch come by sync, with bookmarks here that no space owns.
    @Test func turnedOnFromElsewhereWhatNoSpaceOwnsIsInTheFirst() throws {
        try world { browser, first, second in
            browser.bookmarks.replaceAll(with: [page("Mine"), owned(page("Theirs"), second)])
            browser.switchSpace(to: second)
            browser.prefs.bookmarksPerSpace = true
            #expect(browser.homeSpaceID == first)
            #expect(bar(browser, first) == ["Mine"])
            #expect(bar(browser, second) == ["Theirs"])
            // Nothing written that could undo an owner still to come.
            #expect(browser.bookmarks.roots.map(\.space) == [nil, second])
            let ids = browser.bookmarkActions(try #require(browser.bookmarks.roots.first)).map(\.id)
            #expect(ids.contains("space." + second.uuidString) && !ids.contains("space." + first.uuidString))
        }
    }

    @Test func anImportedProfileStaysInItsSpace() {
        world { browser, first, second in
            browser.bookmarks.takeProfile([page("Dia")], key: "Dia:Test", name: "Dia › Test", space: second)
            for on in [false, true] {
                browser.setBookmarksPerSpace(on)
                #expect(bar(browser, first) == [])
                #expect(bar(browser, second) == ["Dia"])
            }
        }
    }

    @Test func theAgentsSwitchDoesWhatSettingsDoes() throws {
        try world { browser, first, second in
            browser.bookmarks.replaceAll(with: [page("One")])
            let setting = try #require(NativeSetting.all.first { $0.id == "bookmarks-per-space" })
            // No registered window holds this browser in a test: the space
            // the bookmarks go to is then the window in front's, or none.
            try setting.write(browser.prefs, .bool(true))
            #expect(try setting.read(browser.prefs) == .bool(true))
            #expect(throws: NativeFailure.self) { try setting.write(browser.prefs, .string("yes")) }
        }
    }

    @Test func theRowShowsOnlyWithTheBarAndSpaces() throws {
        try world { browser, _, _ in
            let row = try #require(SettingsItem.all.first { $0.id == "bookmarks-per-space" })
            browser.prefs.bookmarkBar = .always
            #expect(row.shown(browser.prefs))
            browser.prefs.usesSpaces = false
            #expect(!row.shown(browser.prefs))
            browser.prefs.usesSpaces = true
            browser.prefs.bookmarkBar = .never
            #expect(!row.shown(browser.prefs))
        }
    }

    // MARK: sync

    private func twins(_ tree: [Bookmark]) throws -> [[String]] {
        SyncShapes.register()
        let journal = try Journal(path: nil, device: "bookmarks-per-space")
        try journal.reconcile(SyncShapes.bookmark, SyncShapes.bookmarks(tree, orders: [:]))
        return SyncShapes.bookmarkTwins(journal.living(SyncShapes.bookmark)).map { $0.map(\.id) }
    }

    private func owned(_ node: Bookmark, _ space: UUID) -> Bookmark {
        var node = node
        node.space = space
        return node
    }

    @Test func joiningSyncKeepsTheSamePageInTwoSpaces() throws {
        let a = UUID(), b = UUID()
        #expect(SyncShapes.syncs("bookmarks.perSpace"))
        #expect(try twins([owned(page("Same"), a), owned(page("Same"), b)]).isEmpty)
        #expect(try twins([owned(.folder("Work", [page("Same")]), a), owned(.folder("Work", [page("Same")]), b)]).isEmpty)
        // The same bar on both Macs, or one that never had bars apart, meets,
        // and the one that knows its space stays.
        #expect(try twins([owned(page("Same"), a), owned(page("Same"), a)]).count == 1)
        #expect(try twins([page("Same"), page("Same")]).count == 1)
        let mine = owned(page("Same"), a)
        for _ in 0..<8 {
            #expect(try twins([page("Same"), mine]).first?.first == mine.id.uuidString)
        }
        #expect(try twins([owned(.folder("Work", [page("Same")]), a), .folder("Work", [page("Same")])]).count == 2)
    }
}
