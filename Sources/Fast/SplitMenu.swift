import AppKit
import SwiftUI

/// The split is the context, even when the press lands on one of its chips.
/// Page commands belong to each page's submenu. Group commands always carry
/// both halves, including Pin from search and Move to > Pinned Tabs.
struct SplitMenu: View {
    let browser: Browser
    let pair: Pair

    private var halves: [Tab] { pair.members.compactMap { browser.tab(id: $0) } }
    private var pinned: Bool { browser.pinPair(of: pair.first) != nil }

    var body: some View {
        if pinned {
            Button("Unpin Pair", mark: "pin.slash") { browser.unpinPair(pair) }.shortcut(.pin)
        } else {
            Button("Pin Pair", mark: "pin") { browser.pinPair(pair) }
                .shortcut(.pin)
                .disabled(!browser.canPinPair(pair))
        }
        Button("Separate All Tabs", mark: "yab.split.slash") { separate() }
        Button("Rename Split…", mark: "pencil") { browser.beginSplitEdit(pair) }
        ChangeIconItem(target: .split(pair.first), mark: "face.smiling")
        Divider()
        Button("Tab Options") {}.disabled(true)
        ForEach(halves, id: \.id) { half in
            Menu { pageActions(half) } label: { Self.line(half) }
        }
        Divider()
        Button("Duplicate", mark: "yab.tabs.plus") { browser.duplicateSplit(pair) }
            .shortcut(.duplicate)
            .disabled(halves.count != pair.members.count || halves.contains(where: \.isBlank))
        Menu("Move to", mark: "arrow.right") {
            if pinned {
                Button("Today", mark: "pin.slash") { browser.unpinPair(pair) }
            } else {
                Button("Pinned Tabs", mark: "pin") { browser.pinPair(pair) }
                    .disabled(!browser.canPinPair(pair))
            }
            SpaceSend(browser: browser, tabs: halves, title: "Space")
            if halves.contains(where: \.keepable) {
                Menu("Folder", mark: "yab.folder.right") {
                    Button("New Folder…", mark: "yab.folder.plus") { browser.newFolder(with: halves) }
                }
            }
        }
        Divider()
        Button("Archive Item", mark: "yab.tabs.x") {
            browser.shut(halves, byKey: true)
        }.shortcut(.closeTab)
        Button("Archive Tabs Below", mark: "yab.tabs.down") { browser.closeAfter(halves) }
            .shortcut(.closeAfter)
            .disabled(browser.sideCloseTargets(halves, before: false).isEmpty)

        // Existing Yab commands stay reachable through menu search. These
        // handlers act on the split, never the half that was right-clicked.
        Menu(ActionMenu.tabSearchActions) {
            Button("Swap Halves", mark: "arrow.left.arrow.right") { browser.swapHalves(pair) }
                .disabled(pair.members.count != 2 || browser.stagePair?.contains(pair.first) != true)
            Button("Copy \(halves.count) URLs", mark: "link") { browser.copyAddresses(halves) }.shortcut(.copyAddress)
            Button("Copy \(halves.count) Markdown Links", mark: "markdown") { browser.copyMarkdownLink(halves) }.shortcut(.copyMarkdownLink)
        }
    }

    @ViewBuilder
    private func pageActions(_ half: Tab) -> some View {
        Button("Separate from Split View", mark: "yab.split.slash") { separate(keeping: half.id) }
        Divider()
        Button(browser.siteMuted(half) ? "Unmute" : "Mute", mark: browser.siteMuted(half) ? "speaker.wave.2" : "speaker.slash") { browser.toggleSiteMute(half) }
            .disabled(!AudioWatch.canMute || half.address?.scheme?.hasPrefix("http") != true)
        Button("Copy Link", mark: "link") { browser.copyAddresses([half]) }.shortcut(.copyAddress).disabled(half.isBlank)
        Button("Copy link as Markdown", mark: "markdown") { browser.copyMarkdownLink([half]) }.shortcut(.copyMarkdownLink).disabled(half.isBlank)
        Divider()
        ChangeIconItem(target: .tab(half.id), mark: "face.smiling")
        Button("Rename…", mark: "pencil") { browser.select(half); browser.beginTabEdit(half) }
            .shortcut(.rename)
            .disabled(half.isBlank || half.pin != nil)
        Divider()
        Button("Archive Item", mark: "yab.tab.x") { browser.shut(half) }.shortcut(.closeTab)
    }

    private func separate(keeping half: Tab.ID? = nil) {
        for tab in halves { tab.pairRest = false }
        browser.separate(pair, keeping: half)
    }

    static func line(_ half: Tab) -> SwiftUI.Label<Text, Image> {
        let words = MenuWidth.cut(half.rowLabel, font: NSFont.menuFont(ofSize: 0)) ?? half.rowLabel
        let mark = half.displayIcon.map(MenuMark.picture) ?? MenuMark.image("globe")
        return SwiftUI.Label { Text(words) } icon: { Image(nsImage: mark) }
    }
}

extension Browser {
    /// Duplicate every page and retain the group's layout and shelf state.
    func duplicateSplit(_ pair: Pair) {
        let halves = pair.members.compactMap { tab(id: $0) }
        guard pairs.contains(pair), halves.count == pair.members.count, halves.allSatisfy({ !$0.isBlank }) else { return }
        duplicate(halves)
        // The copies alone: `chosen` also counts the tab in front.
        let copies = tabs.filter { gathered.contains($0.id) }
        guard copies.count == halves.count, copies.allSatisfy({ copy in !halves.contains { $0 === copy } }) else { return }
        let ids = Dictionary(uniqueKeysWithValues: zip(halves, copies).map { ($0.0.id, $0.1.id) })
        var duplicate = pair
        duplicate.arrange(copies.map(\.id))
        duplicate.minimized = pair.minimized.flatMap { ids[$0] }
        duplicate.parked = pair.parked?.compactMap { ids[$0] }
        duplicate.sizes = pair.sizes.map { sizes in
            Dictionary(uniqueKeysWithValues: sizes.compactMap { id, size in ids[id].map { ($0, size) } })
        }
        duplicate.share = pair.share
        pairs.append(duplicate)
        select(copies.first(where: { !duplicate.resting.contains($0.id) }) ?? copies[0])
        restage()
        writeSession(now: true)
    }
}
