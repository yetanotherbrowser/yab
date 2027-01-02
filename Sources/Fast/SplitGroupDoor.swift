import SwiftUI

/// A compact group chip in the parking shelf, with the group menu and its
/// two anchored submenus kept in the same popover hierarchy.
struct SplitGroupDoor: View {
    fileprivate static let menuWidth: CGFloat = 384
    fileprivate static let searchHeight: CGFloat = 34
    fileprivate static let rowHeight: CGFloat = 72
    fileprivate static let rowStride: CGFloat = 76
    fileprivate static let minimumListHeight: CGFloat = 320
    fileprivate static let maximumListHeight: CGFloat = 420

    let browser: Browser
    let pair: Pair

    @State private var showing = false
    @State private var showingAdds = false
    @State private var showingIconPicker = false
    @State private var hovering = false
    @State private var search = ""
    @State private var addSearch = ""
    @State private var editingName = false
    @State private var nameDraft = ""
    @State private var highlightedMember: Tab.ID?
    @State private var highlightedAdd: Tab.ID?
    @State private var highlightedAddURL = false
    @FocusState private var searchingMembers: Bool
    @FocusState private var searchingAdds: Bool
    @Environment(\.tone) private var tone
    @Environment(\.colorScheme) private var scheme

    private var currentPair: Pair { browser.pair(of: pair.first) ?? pair }
    private var members: [Tab] { currentPair.members.compactMap { browser.tab(id: $0) } }
    private var candidates: [Tab] { browser.tabs.filter { !currentPair.contains($0.id) } }
    private var title: String { browser.splitTitle(currentPair) }
    private var spaceColor: Color {
        Color(nsColor: SpacePaint(browser.prefs).color(dark: scheme == .dark))
    }

    private var matchingMembers: [Tab] {
        matching(members, query: search)
    }

    private var recentSplitTabs: [Browser.Ghost] {
        browser.recentlyClosedSplitTabs(connectedTo: currentPair.first)
    }

    private var matchingRecentTabs: [Browser.Ghost] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return recentSplitTabs }
        return recentSplitTabs.filter {
            [$0.label, $0.title, $0.url.host() ?? "", $0.url.absoluteString]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var matchingItemCount: Int { matchingMembers.count + matchingRecentTabs.count }

    private var listHeight: CGFloat {
        min(Self.maximumListHeight, max(Self.minimumListHeight, CGFloat(matchingItemCount) * Self.rowStride))
    }

    private var matchingCandidates: [Tab] {
        matching(candidates, query: addSearch)
    }

    private var addDestinationURL: URL? {
        let typed = addSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Address.url(from: typed), !Address.isBareName(typed) else { return nil }
        return url
    }

    private var pageForAdding: Tab? {
        if let active = browser.tab(id: browser.activeID), currentPair.contains(active.id),
           !currentPair.resting.contains(active.id) {
            return active
        }
        return currentPair.visible.first.flatMap { browser.tab(id: $0) }
    }

    /// Check the destination side of `canCarry` before opening a URL. This
    /// prevents creating a loose tab when this group cannot accept a pane.
    private var canOpenAddress: Bool {
        guard let page = pageForAdding else { return false }
        return !page.isBlank && browser.splitFits && browser.canHost(page)
    }

    var body: some View {
        Button {
            if showing {
                showing = false
            } else {
                search = ""
                highlightedMember = defaultMemberID
                showing = true
            }
        } label: {
            HStack(spacing: 8) {
                if let customMark = currentPair.customMark {
                    Mark(icon: CustomMarks.image(customMark), letter: members.first?.monogram ?? "S", size: 17)
                        .frame(width: 21, height: 21)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(Quiet.ink(on: tone, browser: browser))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 168, alignment: .leading)
                SplitGroupMark(tabs: members, glyph: browser.prefs.glyph,
                               expanded: hovering || showing)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(SplitGroupChipSurface(emphasized: hovering || showing))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .background {
            GeometryReader { geometry in
                SplitGroupDoorAnchor(flight: browser.splitBook.paneFlight)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(false)
            }
        }
        .onDisappear { browser.splitBook.paneFlight.groupDoor(nil) }
        .accessibilityLabel("Split group: \(title)")
        .popover(isPresented: $showing, arrowEdge: .top) {
            groupMenu
        }
        .onChange(of: showing) { _, open in
            if open {
                highlightedMember = defaultMemberID
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if showing && !editingName && !showingIconPicker { searchingMembers = true }
                }
            } else {
                searchingMembers = false
                searchingAdds = false
                editingName = false
                showingAdds = false
                dismissIconPicker()
                search = ""
                addSearch = ""
            }
        }
        .onChange(of: search) { _, _ in
            highlightedMember = defaultMemberID
        }
        .onChange(of: addSearch) { _, _ in
            selectDefaultAdd()
        }
    }

    private var groupMenu: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if editingName {
                    SplitGroupNameEditor(text: $nameDraft, commit: commitSplitName, cancel: cancelSplitName,
                                         restoreSearchFocus: restoreMemberSearchFocus)
                        .frame(height: 30)
                        .frame(maxWidth: 260, alignment: .leading)
                        .accessibilityLabel("Split group name")
                } else {
                    Button {
                        nameDraft = title
                        editingName = true
                        searchingMembers = false
                    } label: {
                        Text(title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 260, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rename split group, \(title)")
                }

                Spacer(minLength: 4)

                Button {
                    showingIconPicker = true
                } label: {
                    Symbol("face.smiling", size: 15)
                        .foregroundStyle(Palette.muted)
                        .frame(width: 30, height: 30)
                        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .modifier(SplitGroupControlHover())
                .accessibilityLabel("Change split icon")
                .popover(isPresented: $showingIconPicker, arrowEdge: .top) {
                    IconPicker(mark: currentPair.customMark, pick: { mark in
                        browser.setSplitMark(containing: currentPair.first, to: mark)
                        dismissIconPicker()
                    }, close: {
                        dismissIconPicker()
                    }, chooseImage: {
                        dismissIconPicker()
                        let first = currentPair.first
                        CustomMarks.chooseImage { mark in
                            guard let mark else { return }
                            browser.setSplitMark(containing: first, to: mark)
                        }
                    })
                }

                Button {
                    addSearch = ""
                    selectDefaultAdd()
                    showingAdds = true
                } label: {
                    Symbol("plus", size: 15, weight: .medium)
                        .foregroundStyle(Palette.ink)
                        .frame(width: 30, height: 30)
                        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .modifier(SplitGroupControlHover())
                .accessibilityLabel("Add open tab to split")
                .popover(isPresented: $showingAdds, arrowEdge: .top) {
                    addMenu
                }
            }

            HStack(spacing: 8) {
                Symbol("magnifyingglass", size: 14)
                    .foregroundStyle(Palette.muted)
                TextField("Search split tabs", text: $search)
                    .focused($searchingMembers)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onSubmit(chooseHighlightedMember)
                    .onKeyPress(keys: [.downArrow, .upArrow, .escape], phases: .down) { press in
                        switch press.key {
                        case .downArrow:
                            moveMemberHighlight(by: 1)
                        case .upArrow:
                            moveMemberHighlight(by: -1)
                        case .escape:
                            if search.isEmpty { showing = false } else { search = "" }
                        default:
                            return .ignored
                        }
                        return .handled
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.searchHeight)
            .modifier(SplitSearchFieldSurface(focused: searchingMembers, tint: spaceColor))

            ScrollViewReader { scroll in
                ScrollView {
                    if matchingItemCount == 0 {
                        emptyState("No tabs in this split")
                            .frame(maxWidth: .infinity, minHeight: Self.minimumListHeight, alignment: .topLeading)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(matchingMembers, id: \.id) { tab in
                                SplitGroupTabRow(tab: tab, browser: browser,
                                                 highlighted: highlightedMember == tab.id,
                                                 active: tab.id == browser.activeID,
                                                 parked: currentPair.resting.contains(tab.id)) {
                                    focus(tab)
                                }
                                .id(tab.id)
                            }
                            ForEach(matchingRecentTabs) { ghost in
                                SplitGroupRecentTabRow(ghost: ghost,
                                                       highlighted: highlightedMember == ghost.id,
                                                       shy: browser.privateBrowsing) {
                                    reopenRecent(ghost)
                                }
                                .id(ghost.id)
                            }
                        }
                    }
                }
                .frame(height: listHeight)
                .scrollIndicators(.automatic)
                .onChange(of: highlightedMember) { _, id in
                    guard let id else { return }
                    withAnimation(Motion.quick) { scroll.scrollTo(id, anchor: .center) }
                }
            }
        }
        .padding(16)
        .frame(width: Self.menuWidth)
        .modifier(ActionMenuGlass())
    }

    private var addMenu: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Symbol("magnifyingglass", size: 14)
                    .foregroundStyle(Palette.muted)
                TextField("Search open tabs", text: $addSearch)
                    .focused($searchingAdds)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onSubmit(chooseHighlightedAdd)
                    .onKeyPress(keys: [.downArrow, .upArrow, .escape], phases: .down) { press in
                        switch press.key {
                        case .downArrow:
                            moveAddHighlight(by: 1)
                        case .upArrow:
                            moveAddHighlight(by: -1)
                        case .escape:
                            if addSearch.isEmpty { showingAdds = false } else { addSearch = "" }
                        default:
                            return .ignored
                        }
                        return .handled
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.searchHeight)
            .modifier(SplitSearchFieldSurface(focused: searchingAdds, tint: spaceColor))

            ScrollViewReader { scroll in
                ScrollView {
                    if matchingCandidates.isEmpty && addDestinationURL == nil {
                        emptyState("No matching open tabs")
                            .frame(height: 56)
                    } else {
                        LazyVStack(spacing: 4) {
                            if let url = addDestinationURL {
                                SplitGroupOpenAddressRow(url: url, shy: browser.privateBrowsing || pageForAdding?.shy != false,
                                                         highlighted: highlightedAddURL,
                                                         canOpen: canOpenAddress) {
                                    openAndAdd(url)
                                }
                                .id("split-open-address")
                            }
                            ForEach(matchingCandidates, id: \.id) { tab in
                                let canAdd = pageForAdding.map { browser.canCarry(tab, beside: $0) } ?? false
                                SplitGroupTabRow(tab: tab, browser: browser,
                                                 highlighted: highlightedAdd == tab.id,
                                                 active: tab.id == browser.activeID,
                                                 parked: false,
                                                 canAdd: canAdd) {
                                    add(tab)
                                }
                                .id(tab.id)
                            }
                        }
                    }
                }
                .frame(height: min(max(60, CGFloat(matchingCandidates.count + (addDestinationURL == nil ? 0 : 1)) * Self.rowStride), 320))
                .scrollIndicators(.automatic)
                .onChange(of: highlightedAdd) { _, id in
                    guard let id else { return }
                    withAnimation(Motion.quick) { scroll.scrollTo(id, anchor: .center) }
                }
                .onChange(of: highlightedAddURL) { _, selected in
                    guard selected else { return }
                    withAnimation(Motion.quick) { scroll.scrollTo("split-open-address", anchor: .center) }
                }
            }
        }
        .padding(16)
        .frame(width: Self.menuWidth)
        .modifier(ActionMenuGlass())
        .onAppear {
            selectDefaultAdd()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                if showingAdds { searchingAdds = true }
            }
        }
        .onChange(of: showingAdds) { _, open in
            if open {
                selectDefaultAdd()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    if showingAdds { searchingAdds = true }
                }
            } else {
                searchingAdds = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    if showing { searchingMembers = true }
                }
            }
        }
    }

    private var defaultMemberID: Tab.ID? {
        matchingMembers.first(where: { $0.id == browser.activeID })?.id
            ?? matchingMembers.first?.id
            ?? matchingRecentTabs.first?.id
    }

    private var defaultAddID: Tab.ID? {
        matchingCandidates.first(where: { canAdd($0) })?.id
    }

    private func matching(_ tabs: [Tab], query: String) -> [Tab] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tabs }
        return tabs.filter { tab in
            [tab.label, tab.rowLabel, tab.title, tab.address?.host() ?? "", tab.address?.absoluteString ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func canAdd(_ tab: Tab) -> Bool {
        pageForAdding.map { browser.canCarry(tab, beside: $0) } ?? false
    }

    private func commitSplitName() {
        let clean = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var unnamed = currentPair
        unnamed.name = nil
        let defaultName = browser.splitTitle(unnamed)
        _ = browser.renameSplit(containing: currentPair.first,
                                to: clean.isEmpty || clean == defaultName ? nil : clean)
        editingName = false
    }

    private func cancelSplitName() {
        nameDraft = title
        editingName = false
    }

    private func restoreMemberSearchFocus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard showing && !editingName && !showingIconPicker else { return }
            searchingMembers = true
        }
    }

    private func moveMemberHighlight(by step: Int) {
        moveHighlight(in: matchingMembers.map(\.id) + matchingRecentTabs.map(\.id), current: highlightedMember, by: step) {
            highlightedMember = $0
        }
    }

    private func moveAddHighlight(by step: Int) {
        let ids = matchingCandidates.filter(canAdd).map(\.id)
        let hasDestination = addDestinationURL != nil && canOpenAddress
        guard hasDestination else {
            highlightedAddURL = false
            moveHighlight(in: ids, current: highlightedAdd, by: step) { highlightedAdd = $0 }
            return
        }
        let count = ids.count + 1
        let current = highlightedAddURL ? 0
            : highlightedAdd.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 }
                ?? (step > 0 ? -1 : count)
        let next = min(max(current + step, 0), count - 1)
        if next == 0 {
            highlightedAddURL = true
            highlightedAdd = nil
        } else {
            highlightedAddURL = false
            highlightedAdd = ids[next - 1]
        }
    }

    private func moveHighlight(in ids: [Tab.ID], current: Tab.ID?, by step: Int,
                               set: (Tab.ID?) -> Void) {
        guard !ids.isEmpty else { set(nil); return }
        let here = current.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : ids.count)
        set(ids[min(max(here + step, 0), ids.count - 1)])
    }

    private func chooseHighlightedMember() {
        if let tab = matchingMembers.first(where: { $0.id == highlightedMember }) {
            focus(tab)
        } else if let ghost = matchingRecentTabs.first(where: { $0.id == highlightedMember }) {
            reopenRecent(ghost)
        }
    }

    private func chooseHighlightedAdd() {
        if highlightedAddURL, canOpenAddress, let url = addDestinationURL {
            openAndAdd(url)
            return
        }
        guard let tab = matchingCandidates.first(where: { $0.id == highlightedAdd && canAdd($0) })
                ?? matchingCandidates.first(where: canAdd) else { return }
        add(tab)
    }

    private func selectDefaultAdd() {
        let hasDestination = addDestinationURL != nil && canOpenAddress
        highlightedAddURL = hasDestination
        highlightedAdd = hasDestination ? nil : defaultAddID
    }

    private func focus(_ tab: Tab) {
        showing = false
        DispatchQueue.main.async {
            if currentPair.resting.contains(tab.id) {
                browser.restorePane(tab.id)
            } else {
                browser.focus(tab)
            }
        }
    }

    private func reopenRecent(_ ghost: Browser.Ghost) {
        guard let page = pageForAdding else { return }
        showing = false
        DispatchQueue.main.async {
            browser.reopen(ghost)
            guard let restored = browser.active, restored.id != page.id,
                  browser.tabs.contains(where: { $0.id == page.id }) else { return }
            browser.split(restored, with: page)
        }
    }

    private func add(_ tab: Tab) {
        guard canAdd(tab), let page = pageForAdding else { return }
        dismissGroupMenus()
        addSearch = ""
        DispatchQueue.main.async {
            browser.split(tab, with: page)
        }
    }

    private func openAndAdd(_ url: URL) {
        guard canOpenAddress, let page = pageForAdding else { return }
        dismissGroupMenus()
        addSearch = ""
        DispatchQueue.main.async {
            guard browser.splitFits && browser.canHost(page) else { return }
            let tab = browser.open(url, foreground: false, from: page)
            guard browser.canCarry(tab, beside: page) else {
                browser.close(tab)
                return
            }
            browser.split(tab, with: page)
        }
    }

    private func dismissGroupMenus() {
        showing = false
        showingAdds = false
        dismissIconPicker()
        searchingMembers = false
        searchingAdds = false
    }

    private func dismissIconPicker() {
        showingIconPicker = false
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
    }
}

/// A Note keeps its split's recent pages reachable after the split has
/// dissolved. The chip only appears while the Note is the sole page in view.
struct NoteSplitHistoryDoor: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    let recent: [Browser.Ghost]

    @State private var showing = false
    @State private var hovering = false
    @State private var search = ""
    @State private var highlighted: UUID?
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme

    private var spaceColor: Color {
        Color(nsColor: SpacePaint(browser.prefs).color(dark: scheme == .dark))
    }

    private var matchingNote: Bool {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [tab.label, tab.title, "Note"]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private var matchingRecent: [Browser.Ghost] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return recent }
        return recent.filter {
            [$0.label, $0.title, $0.url.host() ?? "", $0.url.absoluteString]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var itemCount: Int { (matchingNote ? 1 : 0) + matchingRecent.count }
    private var listHeight: CGFloat {
        min(SplitGroupDoor.maximumListHeight,
            max(SplitGroupDoor.minimumListHeight, CGFloat(itemCount) * SplitGroupDoor.rowStride))
    }
    private var itemIDs: [UUID] { (matchingNote ? [tab.id] : []) + matchingRecent.map(\.id) }
    private var defaultID: UUID? { itemIDs.first }

    var body: some View {
        NoteSplitHistoryMark(tab: tab, recent: recent, expanded: hovering || showing)
            .frame(height: 30)
            .contentShape(Rectangle())
            .background(Color.clear)
            .onHover { hovering = $0 }
            .onTapGesture { toggle() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recent split tabs for Note")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { toggle() }
            .popover(isPresented: $showing, arrowEdge: .top) {
                menu
            }
            .onChange(of: showing) { _, open in
                if open {
                    highlighted = defaultID
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        if showing { searching = true }
                    }
                } else {
                    searching = false
                    search = ""
                }
            }
            .onChange(of: search) { _, _ in highlighted = defaultID }
    }

    private func toggle() {
        if showing {
            showing = false
        } else {
            search = ""
            highlighted = tab.id
            showing = true
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Note")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(height: 30, alignment: .leading)

            HStack(spacing: 8) {
                Symbol("magnifyingglass", size: 14)
                    .foregroundStyle(Palette.muted)
                TextField("Search split tabs", text: $search)
                    .focused($searching)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onSubmit(chooseHighlighted)
                    .onKeyPress(keys: [.downArrow, .upArrow, .escape], phases: .down) { press in
                        switch press.key {
                        case .downArrow:
                            moveHighlight(by: 1)
                        case .upArrow:
                            moveHighlight(by: -1)
                        case .escape:
                            if search.isEmpty { showing = false } else { search = "" }
                        default:
                            return .ignored
                        }
                        return .handled
                    }
            }
            .padding(.horizontal, 12)
            .frame(height: SplitGroupDoor.searchHeight)
            .modifier(SplitSearchFieldSurface(focused: searching, tint: spaceColor))

            ScrollViewReader { scroll in
                ScrollView {
                    if itemCount == 0 {
                        Text("No matching split tabs")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.muted)
                            .frame(maxWidth: .infinity, minHeight: SplitGroupDoor.minimumListHeight,
                                   alignment: .topLeading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 12)
                    } else {
                        LazyVStack(spacing: 4) {
                            if matchingNote {
                                SplitGroupTabRow(tab: tab, browser: browser,
                                                 highlighted: highlighted == tab.id,
                                                 active: true, parked: false) {
                                    focusNote()
                                }
                                .id(tab.id)
                            }
                            ForEach(matchingRecent) { ghost in
                                SplitGroupRecentTabRow(ghost: ghost,
                                                       highlighted: highlighted == ghost.id,
                                                       shy: browser.privateBrowsing) {
                                    reopenRecent(ghost)
                                }
                                .id(ghost.id)
                            }
                        }
                    }
                }
                .frame(height: listHeight)
                .scrollIndicators(.automatic)
                .onChange(of: highlighted) { _, id in
                    guard let id else { return }
                    withAnimation(Motion.quick) { scroll.scrollTo(id, anchor: .center) }
                }
            }
        }
        .padding(16)
        .frame(width: SplitGroupDoor.menuWidth)
        .modifier(ActionMenuGlass())
    }

    private func moveHighlight(by step: Int) {
        guard !itemIDs.isEmpty else { return }
        let current = highlighted.flatMap(itemIDs.firstIndex(of:)) ?? (step > 0 ? -1 : 0)
        let next = min(itemIDs.count - 1, max(0, current + step))
        highlighted = itemIDs[next]
    }

    private func chooseHighlighted() {
        guard let highlighted else { return }
        if highlighted == tab.id, matchingNote {
            focusNote()
        } else if let ghost = matchingRecent.first(where: { $0.id == highlighted }) {
            reopenRecent(ghost)
        }
    }

    private func focusNote() {
        showing = false
        DispatchQueue.main.async { browser.focus(tab) }
    }

    private func reopenRecent(_ ghost: Browser.Ghost) {
        showing = false
        DispatchQueue.main.async {
            browser.reopen(ghost)
            guard let restored = browser.active, restored.id != tab.id,
                  browser.tabs.contains(where: { $0.id == tab.id }) else { return }
            browser.split(restored, with: tab)
        }
    }
}

private struct NoteSplitHistoryMark: View {
    @ObservedObject var tab: Tab
    let recent: [Browser.Ghost]
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cards = Array(recent.prefix(2))
        let spread: CGFloat = expanded ? 9 : 4.5
        ZStack(alignment: .leading) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, ghost in
                SplitHistoryFavicon(icon: ghost.note == nil ? Favicons.shared.cached(page: ghost.url) : nil,
                                    letter: String(ghost.label.prefix(1)), note: ghost.note != nil)
                    .rotationEffect(.degrees(-5 + Double(index + 1) * (expanded ? 11 : 7)))
                    .offset(x: 2 + CGFloat(index + 1) * spread, y: CGFloat(index + 1) * 0.5)
                    .zIndex(Double(cards.count - index))
            }
            SplitHistoryFavicon(icon: tab.displayIcon, letter: tab.monogram, note: true)
                .rotationEffect(.degrees(-5))
                .offset(x: 2)
                .zIndex(Double(cards.count + 1))
        }
        .frame(width: 25 + CGFloat(cards.count) * spread, height: 26, alignment: .leading)
        .animation(reduceMotion ? nil : Motion.settle, value: expanded)
        .accessibilityHidden(true)
    }
}

private struct SplitHistoryFavicon: View {
    let icon: NSImage?
    let letter: String
    let note: Bool

    var body: some View {
        Group {
            if note && icon == nil {
                Symbol("note.text", size: 13)
                    .foregroundStyle(Palette.ink)
            } else {
                Mark(icon: icon, letter: letter, size: 15)
            }
        }
        .frame(width: 21, height: 21)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                .strokeBorder(Palette.ink.opacity(0.13), lineWidth: 0.75)
        }
    }
}

private struct SplitGroupMark: View {
    let tabs: [Tab]
    let glyph: Glyph
    let expanded: Bool

    var body: some View {
        SplitRowMarks(tabs: tabs, glyph: glyph, expanded: expanded,
                      dimSleeping: false, maxMarks: nil)
    }
}

private struct SplitGroupNameEditor: NSViewRepresentable {
    @Binding var text: String
    let commit: () -> Void
    let cancel: () -> Void
    let restoreSearchFocus: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .semibold)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.isAutomaticTextCompletionEnabled = false
        field.stringValue = text
        context.coordinator.attach(field)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if !context.coordinator.typing, field.stringValue != text { field.stringValue = text }
    }

    final class Field: NSTextField {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.focusAndSelect()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SplitGroupNameEditor
        weak var field: Field?
        var typing = false
        private var finished = false

        init(_ parent: SplitGroupNameEditor) { self.parent = parent }

        func attach(_ field: Field) {
            self.field = field
            field.delegate = self
            field.coordinator = self
        }

        func focusAndSelect() {
            guard let field else { return }
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                guard let editor = field.currentEditor() as? NSTextView else { return }
                editor.selectedTextAttributes = [
                    .backgroundColor: NSColor(Palette.ink.opacity(0.14)),
                    .foregroundColor: Palette.NS.ink,
                ]
                editor.selectAll(nil)
            }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            typing = true
            parent.text = field.stringValue
            typing = false
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finish(commit: true, restoreSearchFocus: true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                finish(commit: false, restoreSearchFocus: true)
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ note: Notification) { finish(commit: true) }

        private func finish(commit: Bool, restoreSearchFocus: Bool = false) {
            guard !finished else { return }
            finished = true
            if commit { parent.commit() } else { parent.cancel() }
            if restoreSearchFocus { parent.restoreSearchFocus() }
        }
    }
}

private struct SplitGroupDoorAnchor: NSViewRepresentable {
    let flight: SplitPaneFlight

    func makeNSView(context: Context) -> SplitGroupDoorAnchorView {
        let view = SplitGroupDoorAnchorView()
        flight.groupDoor(view)
        return view
    }

    func updateNSView(_ view: SplitGroupDoorAnchorView, context: Context) {
        flight.groupDoor(view)
    }
}

private final class SplitGroupDoorAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct SplitGroupTabRow: View {
    @ObservedObject var tab: Tab
    let browser: Browser
    let highlighted: Bool
    let active: Bool
    let parked: Bool
    var canAdd = true
    let choose: () -> Void

    @State private var hovering = false
    @State private var preview: NSImage?

    private var subtitle: String {
        let location = tab.address?.host() ?? (tab.isBlank ? "Blank tab" : tab.title)
        return parked ? "\(location) · Parked" : location
    }

    private func loadPreview() {
        if let cached = browser.splitShots[tab.id] ?? tab.splitPreview ?? tab.cover ?? PageStills.shared.picture(of: tab.id) {
            preview = cached
            return
        }
        tab.glance(width: 120) { image in
            preview = image ?? SplitPaneFlight.placeholder(tab, size: CGSize(width: 360, height: 480))
        }
    }

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                SplitGroupPagePreview(image: preview,
                                      icon: (tab.customMark != nil || browser.prefs.glyph == .icons) ? tab.displayIcon : nil,
                                      letter: tab.monogram, note: tab.note != nil,
                                      url: tab.address, shy: tab.shy || browser.privateBrowsing)

                VStack(alignment: .leading, spacing: 4) {
                    Text(tab.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if !canAdd {
                    Symbol("exclamationmark.circle", size: 14)
                        .foregroundStyle(Palette.muted)
                } else if active {
                    Symbol("checkmark", size: 14, weight: .semibold)
                        .foregroundStyle(Palette.ink)
                } else if canAdd {
                    Symbol("arrow.turn.down.left", size: 12, weight: .medium)
                        .foregroundStyle(Palette.muted.opacity(hovering || highlighted ? 1 : 0))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: SplitGroupDoor.rowHeight)
            .background {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.ink.opacity(highlighted ? 0.12 : hovering ? 0.12 : active ? 0.035 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(highlighted ? 0.16 : hovering ? 0.16 : 0), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .background(SplitPointerHoverArea { hovering = $0 })
        }
        .buttonStyle(.plain)
        .disabled(!canAdd)
        .opacity(canAdd ? 1 : 0.48)
        .accessibilityLabel(parked ? "Restore and focus \(tab.label)" : canAdd ? "Focus \(tab.label)" : "Cannot add \(tab.label) to this split")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .task(id: tab.id) { loadPreview() }
    }
}

private struct SplitGroupRecentTabRow: View {
    let ghost: Browser.Ghost
    let highlighted: Bool
    let shy: Bool
    let choose: () -> Void

    @State private var hovering = false
    @State private var preview: NSImage?
    private var detail: String {
        let location = ghost.note == nil ? (ghost.url.host() ?? Address.pretty(ghost.url)) : "Note"
        return "\(location) · Recently closed"
    }

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                SplitGroupPagePreview(image: preview,
                                      icon: nil, letter: String(ghost.label.prefix(1)),
                                      note: ghost.note != nil, url: ghost.url, shy: shy)

                VStack(alignment: .leading, spacing: 4) {
                    Text(ghost.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Symbol("arrow.turn.down.left", size: 12, weight: .medium)
                    .foregroundStyle(Palette.muted.opacity(hovering || highlighted ? 1 : 0))
            }
            .padding(.horizontal, 8)
            .frame(height: SplitGroupDoor.rowHeight)
            .background {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.ink.opacity(highlighted ? 0.12 : hovering ? 0.12 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(highlighted ? 0.16 : hovering ? 0.16 : 0), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .background(SplitPointerHoverArea { hovering = $0 })
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reopen \(ghost.label) in this split")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .task(id: ghost.id) { preview = PageStills.shared.picture(of: ghost.id) }
    }
}

private struct SplitGroupPagePreview: View {
    let image: NSImage?
    let icon: NSImage?
    let letter: String
    let note: Bool
    let url: URL?
    let shy: Bool

    private static let size = CGSize(width: 48, height: 64)

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(Palette.ground) // design: empty portrait thumbnail until a page preview is available
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipped()

            Group {
                if note {
                    Symbol("note.text", size: 12)
                } else if let url {
                    SplitAddressIcon(url: url, shy: shy, side: 18, letter: letter)
                } else {
                    Mark(icon: icon, letter: letter, size: 18)
                }
            }
            .frame(width: 22, height: 22)
            .background(Palette.ground, in: RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(0.2), lineWidth: 0.75)
            }
            .padding(2)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(Palette.ink.opacity(0.14), lineWidth: 0.75)
        }
        .accessibilityHidden(true)
    }
}

private struct SplitGroupOpenAddressRow: View {
    let url: URL
    let shy: Bool
    let highlighted: Bool
    let canOpen: Bool
    let choose: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                SplitAddressIcon(url: url, shy: shy)
                    .frame(width: 24, height: 24)
                    .background(Palette.ground,
                                in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Open \(Address.pretty(url))")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Symbol("arrow.turn.down.left", size: 12, weight: .medium)
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: SplitGroupDoor.rowHeight)
            .background {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.ink.opacity(highlighted ? 0.12 : hovering ? 0.12 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(highlighted ? 0.16 : hovering ? 0.16 : 0), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .background(SplitPointerHoverArea { hovering = $0 })
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .opacity(canOpen ? 1 : 0.48)
        .accessibilityLabel("Open \(Address.pretty(url)) in this split")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct SplitGroupChipSurface: ViewModifier {
    let emphasized: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = Capsule()
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .background(.regularMaterial, in: shape)
                .glassEffect(.regular, in: shape)
                .overlay(shape.fill(Color.primary.opacity(emphasized ? 0.055 : 0)))
                .overlay(shape.strokeBorder(Palette.ink.opacity(emphasized ? 0.2 : 0.14), lineWidth: 1))
        } else {
            content
                .background(Palette.ground.opacity(emphasized ? 0.82 : 0.68), in: shape)
                .overlay(shape.fill(Color.primary.opacity(emphasized ? 0.055 : 0)))
                .overlay(shape.strokeBorder(Palette.ink.opacity(emphasized ? 0.2 : 0.14), lineWidth: 1))
        }
    }
}

private struct SplitGroupControlHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(hovering ? Palette.ink.opacity(0.1) : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .onHover { hovering = $0 }
    }
}

struct SplitSearchFieldSurface: ViewModifier {
    let focused: Bool
    let tint: Color

    func body(content: Content) -> some View {
        let shape = Capsule()
        content
            .background { FieldGlass(shape: shape) }
            .overlay {
                ZStack {
                    shape
                        .stroke(focused ? tint.opacity(0.3) : .clear, lineWidth: 8)
                        .blur(radius: focused ? 5 : 0)
                        .padding(-4)
                    shape.strokeBorder(focused ? tint.opacity(0.85) : .clear,
                                       lineWidth: focused ? 1.5 : 0)
                }
                .allowsHitTesting(false)
            }
            .animation(Motion.quick, value: focused)
    }
}
