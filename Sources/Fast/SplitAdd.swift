import SwiftUI

/// The empty tile opens Customize, even after the last action is removed.
struct SplitAddGrid {
    let columns: Int
    let rows: [[SplitChoice?]]

    init(choices: [SplitChoice], search: String) {
        var items = choices.map(Optional.some)
        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(nil) }
        let count = items.count > 6 ? 4 : 3
        columns = count
        rows = stride(from: 0, to: items.count, by: count).map {
            Array(items[$0..<min($0 + count, items.count)])
        }
    }

    var height: CGFloat {
        min(320, CGFloat(rows.count) * 88 + CGFloat(max(0, rows.count - 1)) * 8)
    }
}

/// The same actions are available from the address band and the sidebar plate.
struct SplitAddDoor: View {
    static let topWidth: CGFloat = 64
    static let shelfGap: CGFloat = 10
    let browser: Browser
    let tab: Tab
    let inBand: Bool
    var atTop = false
    @State private var showing = false
    @State private var hovering = false
    @State private var search = ""
    @AppStorage("split.add.actions") private var storedActions = SplitAction.defaults
    @AppStorage("split.add.custom") private var storedCustom = "[]"
    @State private var customizing = false
    @State private var draft: [SplitChoice] = []
    @State private var customDraft: [CustomSplitAction] = []
    @State private var editingCustom: CustomSplitAction?
    @State private var customName = ""
    @State private var customURL = ""
    @State private var dragging: SplitChoice?
    @State private var dragStart: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var settlingDrag = false
    @FocusState private var searching: Bool
    @Environment(\.tone) private var tone
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shy: Bool { tab.shy || browser.privateBrowsing }

    private var spaceColor: NSColor {
        SpacePaint(browser.prefs).color(dark: scheme == .dark)
    }

    private var buttonInk: Color {
        spaceColor.contrast(with: .white) >= spaceColor.contrast(with: .black) ? .white : .black
    }

    var body: some View {
        Button {
            search = ""
            customizing = false
            editingCustom = nil
            showing.toggle()
        } label: {
            if inBand {
                HStack(spacing: 4) {
                    Symbol(showing ? "sidebar.right" : "plus", size: 12, weight: .semibold)
                    Text("Add").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(buttonInk)
                .padding(.horizontal, 10)
                .frame(width: atTop ? Self.topWidth : nil)
                .frame(height: 26)
                .background(Color(nsColor: spaceColor), in: Capsule())
                .overlay(Capsule().strokeBorder(buttonInk.opacity(0.15), lineWidth: 1))
                .opacity(hovering || showing ? 1 : 0.92)
            } else {
                Symbol(showing ? "sidebar.right" : "plus", size: SidePlate.glyph + 1, weight: .medium)
                    .foregroundStyle(showing || hovering ? Palette.ink : Palette.muted(on: tone))
                    .frame(width: SidePlate.door, height: SidePlate.door)
                    .background(showing || hovering ? Palette.hover(on: tone) : .clear,
                                in: RoundedRectangle(cornerRadius: Radius.control))
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityLabel("Add to Split View")
        .onReceive(NotificationCenter.default.publisher(for: .openSplitAdd)) { notice in
            guard let owner = notice.object as? Browser, owner === browser,
                  atTop == browser.splitAddAtTop else { return }
            if !atTop && browser.splitShown {
                guard browser.stagePair?.visible.last == tab.id else { return }
            } else {
                guard browser.activeID == tab.id, atTop || inBand == (tab.hasNativePage || !browser.prefs.sidebar) else { return }
            }
            search = ""
            customizing = false
            editingCustom = nil
            showing = true
        }
        .popover(isPresented: $showing, arrowEdge: .top) {
            ZStack(alignment: .topLeading) {
            if editingCustom != nil {
                customForm
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if customizing {
                customize
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
            let grid = SplitAddGrid(choices: filtered, search: search)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Symbol("magnifyingglass", size: 14)
                        .foregroundStyle(Palette.muted)
                    TextField("Search split options", text: $search)
                        .focused($searching)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .onSubmit {
                            if let openURL { chooseURL(openURL) }
                            else if let first = filtered.first { choose(first) }
                        }
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .modifier(SplitSearchFieldSurface(focused: searching, tint: Color(nsColor: spaceColor)))
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let openURL {
                            SplitAddOpenURLRow(url: openURL, shy: shy) { chooseURL(openURL) }
                        }
                        if !grid.rows.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(grid.rows.indices, id: \.self) { row in
                                    HStack(alignment: .top, spacing: 8) {
                                        ForEach(grid.rows[row].indices, id: \.self) { column in
                                            if let option = grid.rows[row][column] {
                                                tile(option)
                                            } else {
                                                Button {
                                                    draft = actions
                                                    customDraft = customs
                                                    clearReorder()
                                                    withAnimation(reduceMotion ? nil : Motion.reshape) { customizing = true }
                                                } label: {
                                                    Symbol("plus", size: 22, weight: .medium)
                                                        .foregroundStyle(Palette.ink)
                                                        .frame(maxWidth: .infinity)
                                                        .frame(height: 88)
                                                        .contentShape(Rectangle())
                                                        .modifier(SplitItemHover())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("Customize split options")
                                            }
                                        }
                                        if grid.rows[row].count < grid.columns {
                                            ForEach(grid.rows[row].count..<grid.columns, id: \.self) { _ in
                                                Color.clear.frame(maxWidth: .infinity).frame(height: 88)
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                    }
                                }
                            }
                        } else if openURL == nil {
                            Text("No matching options")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recentSplitTabs.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                                Text("Recents")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Palette.muted)
                                    .padding(.top, 2)
                                LazyVStack(spacing: 2) {
                                    ForEach(recentSplitTabs) { ghost in
                                        SplitAddRecentRow(ghost: ghost, shy: shy) { reopenRecent(ghost) }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(height: menuContentHeight(grid: grid))
                .scrollIndicators(.automatic)
            }
            .padding(16)
            .frame(width: 384)
            .onAppear {
                // The native popover must finish presenting before the field
                // takes focus, so the first layout installs hover tracking.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if showing && !customizing && editingCustom == nil { searching = true }
                }
            }
            .transition(.move(edge: .leading).combined(with: .opacity))
            }
            }
            .frame(width: 384)
            .animation(reduceMotion ? nil : Motion.reshape, value: customizing)
            .animation(reduceMotion ? nil : Motion.reshape, value: editingCustom)
            .clipped()
            .modifier(ActionMenuGlass())
        }
    }

    private func tile(_ option: SplitChoice) -> some View {
        let selected = !search.isEmpty && filtered.first == option
        return Button {
            choose(option)
        } label: {
            VStack(spacing: 8) {
                SplitActionIcon(action: option, shy: shy)
                    .frame(height: 44)
                    .allowsHitTesting(false)
                Text(option.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(selected ? 0.1 : 0),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
            .modifier(SplitItemHover())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
    }

    private var customize: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Customize").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Reset") { withAnimation(Motion.settle) { draft = SplitAction.defaultList.map(SplitChoice.builtin) } }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.muted)
                Button("Done") {
                    let data = (try? String(decoding: JSONEncoder().encode(customDraft), as: UTF8.self)) ?? "[]"
                    clearReorder()
                    withAnimation(reduceMotion ? nil : Motion.reshape) {
                        storedCustom = data
                        storedActions = draft.map(\.id).joined(separator: ",")
                        customizing = false
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.3)) {
                        if !customizing { searching = true }
                    }
                }
                .buttonStyle(.yab(.secondary, .regular))
            }
            Text("Choose up to 8 actions")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.muted)
            Button { editCustom(CustomSplitAction(id: UUID().uuidString, name: "", address: "")) } label: {
                HStack(spacing: 8) {
                    Symbol("plus", size: 13)
                    Text("Custom website…").font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(SplitItemHover())
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(draft) { action in
                        actionRow(action, shown: true)
                            .opacity(dragging == action ? 0.001 : 1)
                            .overlay {
                                if dragging == action {
                                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                    HStack(spacing: 10) {
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                        Text("Not shown").font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                    }
                    .padding(.vertical, 12)
                    ForEach(catalog.filter { !draft.contains($0) }) { action in
                        actionRow(action, shown: false)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let dragging, let start = dragStart {
                        actionRow(dragging, shown: true, lifted: true)
                            .frame(maxWidth: .infinity)
                            .offset(y: CGFloat(start) * 38 + dragOffset)
                            .allowsHitTesting(false)
                            .transaction {
                                if !settlingDrag {
                                    $0.animation = nil
                                    $0.disablesAnimations = true
                                }
                            }
                    }
                }
            }
            .frame(height: 370)
            .scrollIndicators(.automatic)
        }
        .padding(16)
        .frame(width: 384)
    }

    private var customForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Custom website").font(.system(size: 17, weight: .semibold))
            TextField("Name", text: $customName)
                .modifier(EditorInputStyle())
            TextField("Website URL", text: $customURL)
                .modifier(EditorInputStyle())
                .onSubmit { saveCustom() }
            HStack {
                Button("Cancel") { closeCustom() }
                    .buttonStyle(.yab(.secondary, .regular))
                Spacer()
                Button("Save") { saveCustom() }
                    .buttonStyle(.yab(.primary, .regular))
                    .disabled(customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || validCustomURL == nil)
            }
        }
        .padding(16)
        .frame(width: 384)
    }

    private var validCustomURL: URL? {
        let text = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: full), let host = url.host(), host.contains("."),
              ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func editCustom(_ item: CustomSplitAction) {
        customName = item.name
        customURL = item.address
        withAnimation(reduceMotion ? nil : Motion.reshape) { editingCustom = item }
    }

    private func closeCustom() {
        withAnimation(reduceMotion ? nil : Motion.reshape) { editingCustom = nil }
    }

    private func saveCustom() {
        guard var item = editingCustom, let url = validCustomURL else { return }
        item.name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty else { return }
        item.address = url.absoluteString
        if let index = customDraft.firstIndex(where: { $0.id == item.id }) { customDraft[index] = item }
        else { customDraft.append(item) }
        if let index = draft.firstIndex(where: { $0.id == SplitChoice.custom(item).id }) { draft[index] = .custom(item) }
        else if draft.count < 8 { draft.append(.custom(item)) }
        closeCustom()
    }

    private func reorder(_ action: SplitChoice, value: DragGesture.Value) {
        guard !settlingDrag, let index = draft.firstIndex(of: action) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        if dragging == nil {
            withTransaction(transaction) {
                dragging = action
                dragStart = index
            }
        }
        guard dragging == action, let start = dragStart else { return }
        let target = min(max(start + Int((value.translation.height / 38).rounded()), 0), draft.count - 1)
        withTransaction(transaction) { dragOffset = value.translation.height }
        if target != index {
            withAnimation(reduceMotion ? nil : Motion.settle) {
                draft.move(fromOffsets: IndexSet(integer: index), toOffset: target > index ? target + 1 : target)
            }
        }
    }

    private func endReorder() {
        guard let dragging, let start = dragStart, let index = draft.firstIndex(of: dragging) else {
            clearReorder()
            return
        }
        settlingDrag = true
        withAnimation(reduceMotion ? nil : Motion.settle) {
            dragOffset = CGFloat(index - start) * 38
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.3)) {
            if self.dragging == dragging { clearReorder() }
        }
    }

    private func clearReorder() {
        dragging = nil
        dragStart = nil
        dragOffset = 0
        settlingDrag = false
    }

    private func actionRow(_ action: SplitChoice, shown: Bool, lifted: Bool = false) -> some View {
        SplitActionRow(action: action, shy: shy, shown: shown, canAdd: draft.count < 8,
                       held: lifted, drag: { reorder(action, value: $0) }, end: endReorder, edit: {
                           if case .custom(let item) = action { editCustom(item) }
                       }, delete: {
                           if case .custom(let item) = action {
                               withAnimation(reduceMotion ? nil : Motion.settle) {
                                   customDraft.removeAll { $0.id == item.id }
                                   draft.removeAll { $0.id == action.id }
                               }
                           }
                       }, change: {
                           withAnimation(reduceMotion ? nil : Motion.settle) {
                               if shown { draft.removeAll { $0 == action } }
                               else if draft.count < 8 { draft.append(action) }
                           }
                       })
    }

    private var customs: [CustomSplitAction] {
        (try? JSONDecoder().decode([CustomSplitAction].self, from: Data(storedCustom.utf8))) ?? []
    }

    private var catalog: [SplitChoice] {
        SplitAction.allCases.map(SplitChoice.builtin) + customDraft.map(SplitChoice.custom)
    }

    private var actions: [SplitChoice] {
        var seen = Set<SplitChoice>()
        let available = SplitAction.allCases.map(SplitChoice.builtin) + customs.map(SplitChoice.custom)
        let parsed = storedActions.split(separator: ",").compactMap { id in available.first { $0.id == String(id) } }
        return Array(parsed.filter { seen.insert($0).inserted }.prefix(8))
    }

    private func menuContentHeight(grid: SplitAddGrid) -> CGFloat {
        var height: CGFloat = 0
        if openURL != nil { height += 36 }
        if !grid.rows.isEmpty {
            if height > 0 { height += 12 }
            height += grid.height
        } else if openURL == nil {
            height += 20
        }
        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recentSplitTabs.isEmpty {
            height += (height > 0 ? 12 : 0) + 1 + 8 + 18 + 6 + CGFloat(min(recentSplitTabs.count, 6)) * 38
        }
        return min(420, max(36, height))
    }

    private var openURL: URL? {
        let typed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Address.url(from: typed), !Address.isBareName(typed) else { return nil }
        return url
    }

    private var recentSplitTabs: [Browser.Ghost] {
        browser.recentlyClosedSplitTabs(connectedTo: tab.id)
    }

    private var filtered: [SplitChoice] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return actions }
        let available = SplitAction.allCases.map(SplitChoice.builtin) + customs.map(SplitChoice.custom)
        return (actions + available.filter { !actions.contains($0) }).filter {
            ($0.title + " " + $0.category + " " + $0.alias).localizedCaseInsensitiveContains(query)
        }
    }

    private func choose(_ option: SplitChoice) {
        showing = false
        DispatchQueue.main.async { perform(option) }
    }

    private func chooseURL(_ url: URL) {
        showing = false
        DispatchQueue.main.async {
            browser.focus(tab)
            _ = browser.splitOpen(url, beside: tab)
        }
    }

    private func reopenRecent(_ ghost: Browser.Ghost) {
        showing = false
        DispatchQueue.main.async {
            browser.reopen(ghost)
            guard let restored = browser.active, restored.id != tab.id else { return }
            browser.split(restored, with: tab)
        }
    }

    private func perform(_ option: SplitChoice) {
        browser.focus(tab)
        guard case .builtin(let action) = option else {
            if let url = option.url { _ = browser.splitOpen(url, beside: tab) }
            return
        }
        switch action {
        case .webpage: browser.openFresh(.split)
        case .chat:
            browser.newChat()
            browser.moveChat(open: true)
        case .note: browser.splitNote(beside: tab)
        case .schedule: browser.splitRoutine(beside: tab)
        default:
            if let url = action.url { _ = browser.splitOpen(url, beside: tab) }
        }
    }
}

private struct SplitAddOpenURLRow: View {
    let url: URL
    let shy: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                SplitAddressIcon(url: url, shy: shy)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Open website")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                    Text(url.absoluteString)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Symbol("return", size: 12)
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 42)
            .contentShape(Rectangle())
            .background(Color.primary.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .modifier(SplitItemHover())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open website \(url.absoluteString) in split")
    }
}

/// Private addresses never reach the shared favicon cache or downloader.
/// Typed addresses fall back to a globe, saved actions and recents to a letter.
struct SplitAddressIcon: View {
    let page: URL?
    private let side: CGFloat
    private let letter: String?
    @State private var revision = 0

    init(url: URL, shy: Bool, side: CGFloat = 24, letter: String? = nil) {
        page = shy ? nil : url
        self.side = side
        self.letter = letter
    }

    @ViewBuilder
    private func mark(_ icon: NSImage?) -> some View {
        if let letter {
            Mark(icon: icon, letter: letter, size: side)
        } else if let icon {
            Mark(icon: icon, letter: String((page?.host()?.first ?? "W").uppercased()), size: side * 0.8)
        } else {
            Symbol("globe", size: side * 0.6)
                .foregroundStyle(Palette.muted)
        }
    }

    var body: some View {
        Group {
            if let page {
                let _ = revision
                mark(Favicons.shared.cached(page: page))
                    .onAppear { Favicons.shared.fetch(page: page) }
                    .onReceive(Favicons.shared.changes) { host in
                        if Favicons.site(page) == host || page.host() == host { revision += 1 }
                    }
            } else {
                mark(nil)
            }
        }
        .frame(width: side, height: side)
    }
}

private struct SplitAddRecentRow: View {
    let ghost: Browser.Ghost
    let shy: Bool
    let choose: () -> Void

    private var detail: String {
        ghost.note == nil ? Address.pretty(ghost.url) : "Note"
    }

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 8) {
                Group {
                    if ghost.note != nil {
                        Symbol("note.text", size: 14)
                    } else {
                        SplitAddressIcon(url: ghost.url, shy: shy, side: 22, letter: String(ghost.label.prefix(1)))
                    }
                }
                .frame(width: 24, height: 24)
                Text(ghost.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text("· " + detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .contentShape(Rectangle())
            .modifier(SplitItemHover())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reopen \(ghost.label) in split")
    }
}

enum SplitAction: String, CaseIterable, Identifiable {
    case webpage, chat, note, schedule, claude
    case gmail, meet, calendar, docs, sheets, slides, forms
    case notion, confluence, linear, figma, figjam, canva, gist, paper, zoom, chatgpt

    static let defaultList: [Self] = [.webpage, .chat, .note, .schedule]
    static let defaults = defaultList.map(\.rawValue).joined(separator: ",")
    var id: Self { self }

    var title: String {
        switch self {
        case .webpage: return "New tab"
        case .chat: return "Chat"
        case .note: return "Note"
        case .schedule: return "Routines"
        case .claude: return "Claude"
        case .gmail: return "Gmail"
        case .meet: return "Google Meet"
        case .calendar: return "Google Calendar"
        case .docs: return "Google Docs"
        case .sheets: return "Google Sheets"
        case .slides: return "Google Slides"
        case .forms: return "Google Forms"
        case .notion: return "Notion"
        case .confluence: return "Confluence"
        case .linear: return "Linear"
        case .figma: return "Figma"
        case .figjam: return "FigJam"
        case .canva: return "Canva"
        case .gist: return "GitHub Gist"
        case .paper: return "Dropbox Paper"
        case .zoom: return "Zoom"
        case .chatgpt: return "ChatGPT"
        }
    }

    var category: String {
        switch self {
        case .webpage: return "Webpage"
        case .chat, .claude, .chatgpt: return "Chat"
        case .note, .notion, .confluence: return "Page"
        case .schedule: return "Routine"
        case .gmail: return "Email"
        case .meet, .zoom: return "Meeting"
        case .calendar: return "Event"
        case .docs: return "Doc"
        case .sheets: return "Sheet"
        case .slides: return "Slides"
        case .forms: return "Form"
        case .linear: return "Issue"
        case .figma, .canva: return "Design"
        case .figjam: return "FigJam"
        case .gist: return "Gist"
        case .paper: return "Paper"
        }
    }

    var alias: String { self == .schedule ? "schedule routine recurring" : "" }

    var url: URL? {
        let address: String
        switch self {
        case .claude: address = "https://claude.ai/new"
        case .gmail: address = "https://mail.google.com/"
        case .meet: address = "https://meet.google.com/"
        case .calendar: address = "https://calendar.google.com/"
        case .docs: address = "https://docs.google.com/document/"
        case .sheets: address = "https://docs.google.com/spreadsheets/"
        case .slides: address = "https://docs.google.com/presentation/"
        case .forms: address = "https://docs.google.com/forms/"
        case .notion: address = "https://www.notion.so/"
        case .confluence: address = "https://www.atlassian.com/software/confluence"
        case .linear: address = "https://linear.app/"
        case .figma: address = "https://www.figma.com/files/"
        case .figjam: address = "https://www.figma.com/figjam/"
        case .canva: address = "https://www.canva.com/"
        case .gist: address = "https://gist.github.com/"
        case .paper: address = "https://paper.dropbox.com/"
        case .zoom: address = "https://zoom.us/"
        case .chatgpt: address = "https://chatgpt.com/"
        default: return nil
        }
        return URL(string: address)
    }
}

struct CustomSplitAction: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var address: String
}

enum SplitChoice: Hashable, Identifiable {
    case builtin(SplitAction)
    case custom(CustomSplitAction)

    var id: String {
        switch self {
        case .builtin(let action): return action.rawValue
        case .custom(let action): return "custom:" + action.id
        }
    }
    var title: String {
        switch self {
        case .builtin(let action): return action.title
        case .custom(let action): return action.name
        }
    }
    var category: String {
        switch self {
        case .builtin(let action): return action.category
        case .custom: return "Website"
        }
    }
    var alias: String {
        if case .builtin(let action) = self { return action.alias }
        return ""
    }
    var url: URL? {
        switch self {
        case .builtin(let action): return action.url
        case .custom(let action): return URL(string: action.address)
        }
    }
}

private struct SplitActionIcon: View {
    let action: SplitChoice
    let shy: Bool
    var side: CGFloat = 40

    var body: some View {
        Group {
            if case .builtin(let builtin) = action {
                BuiltinSplitActionIcon(action: builtin, shy: shy, side: side)
            } else if let url = action.url {
                SplitAddressIcon(url: url, shy: shy, side: side * 0.72, letter: String(action.title.prefix(1)))
                    .frame(width: side, height: side)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BuiltinSplitActionIcon: View {
    let action: SplitAction
    let shy: Bool
    var side: CGFloat = 40

    var body: some View {
        Group {
            switch action {
            case .webpage: PenTileView(symbol: "rectangle.split.3x1", tint: .systemTeal, side: side, paper: false)
            case .chat: PenTileView(page: .agents, side: side, paper: false)
            case .note: PenTileView(page: .agentMemory, side: side, paper: false)
            case .schedule: PenTileView(page: .agentRoutines, side: side, paper: false)
            case .gmail, .meet, .calendar, .docs, .sheets, .slides, .forms:
                if let icon = SplitGoogleMarks.icon(action) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .scaledToFit()
                        .frame(width: side, height: side)
                }
            default:
                if let url = action.url {
                    SplitAddressIcon(url: url, shy: shy, side: side * 0.72, letter: String(action.title.prefix(1)))
                        .frame(width: side, height: side)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private enum SplitGoogleMarks {
    private static let images: [SplitAction: NSImage] = {
        var images: [SplitAction: NSImage] = [:]
        for action in [SplitAction.meet, .docs, .sheets, .slides, .forms] {
            if let url = Bundle.main.url(forResource: action.rawValue, withExtension: "png", subdirectory: "Google") {
                images[action] = NSImage(contentsOf: url)
            }
        }
        return images
    }()

    static func icon(_ action: SplitAction) -> NSImage? {
        switch action {
        case .gmail: return GoogleMarks.gmail
        case .calendar: return GoogleMarks.calendar
        default: return images[action]
        }
    }
}

private struct SplitActionRow: View {
    let action: SplitChoice
    let shy: Bool
    let shown: Bool
    let canAdd: Bool
    let held: Bool
    let drag: (DragGesture.Value) -> Void
    let end: () -> Void
    let edit: () -> Void
    let delete: () -> Void
    let change: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if shown {
                    Symbol("line.3.horizontal", size: 13)
                        .frame(width: 20, height: 30)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
                            .onChanged(drag).onEnded { _ in end() })
                } else {
                    Symbol("line.3.horizontal", size: 13).frame(width: 20).opacity(0.35)
                }
            }
            .foregroundStyle(Palette.muted)
            .accessibilityHidden(true)
            SplitActionIcon(action: action, shy: shy, side: 24)
            Text(action.title).font(.system(size: 13, weight: .medium))
            if action.category != "Chat" && action.category != "Webpage" && action.category != "Page" {
                Text("· " + action.category).font(.system(size: 13)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 4)
            if case .custom = action {
                Button(action: edit) {
                    Symbol("pencil", size: 12).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit " + action.title)
            }
            Button(action: change) {
                Symbol(shown ? "xmark" : "plus", size: 13)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!shown && !canAdd)
            .accessibilityLabel((shown ? "Remove " : "Add ") + action.title)
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(Color.primary.opacity(held ? 0.16 : hovering ? 0.1 : 0),
                    in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .scaleEffect(held ? 1.02 : 1)
        .shadow(color: .black.opacity(held ? 0.18 : 0), radius: 5, y: 2) // design: Lift only the row held by the pointer.
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .contextMenu {
            if case .custom = action {
                Button("Edit website…", action: edit)
                Button("Delete website", role: .destructive, action: delete)
            }
        }
    }
}


/// A highlight local to the item under the pointer.
private struct SplitItemHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(hovering ? Color.primary.opacity(0.1) : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .background(SplitPointerHoverArea { hovering = $0 })
    }
}

/// A tracking area behind a menu item catches hover even when a child view,
/// glass layer, or SwiftUI button is the frontmost view under the pointer.
struct SplitPointerHoverArea: NSViewRepresentable {
    let change: (Bool) -> Void

    func makeNSView(context: Context) -> SplitPointerHoverView {
        SplitPointerHoverView(change: change)
    }

    func updateNSView(_ view: SplitPointerHoverView, context: Context) {
        view.change = change
    }
}

final class SplitPointerHoverView: NSView {
    var change: (Bool) -> Void
    private var inside = false
    private var tracking: NSTrackingArea?

    init(change: @escaping (Bool) -> Void) {
        self.change = change
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(next)
        tracking = next
        DispatchQueue.main.async { [weak self] in self?.refreshPointerState() }
    }

    override func mouseEntered(with event: NSEvent) { set(true) }
    override func mouseExited(with event: NSEvent) { set(false) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, inside else { return }
        inside = false
        let change = change
        DispatchQueue.main.async { change(false) }
    }

    private func refreshPointerState() {
        guard let window, window.isVisible else { set(false); return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        set(bounds.contains(point))
    }

    private func set(_ on: Bool) {
        guard on != inside else { return }
        inside = on
        change(on)
    }
}

extension Notification.Name {
    static let openSplitAdd = Notification.Name("yab.openSplitAdd")
}

extension Browser {
    /// Width available to each visible pane in the current split.
    func splitBandWidth(_ id: Tab.ID) -> CGFloat {
        guard let group = stagePair, group.visible.contains(id), group.visible.count > 1 else {
            return splitBook.place.width
        }
        let panes = group.visible
        let bounds = CGRect(origin: .zero, size: splitBook.place.size)
        if panes.count == 2 {
            let layout = SplitLayout(share: splitDrag.share ?? group.share)
            return layout.frame(for: panes[0] == id ? .left : .right, in: bounds).width
        }
        let frames = ManySplitLayout.frames(in: bounds, count: panes.count, sizes: splitDrag.many ?? group.visibleSizes)
        return frames[panes.firstIndex(of: id)!].width
    }

    var splitAddAtTop: Bool {
        guard let group = pair(of: activeID) else { return false }
        return group.members.count >= 3 || !group.resting.isEmpty
            || pendingPane.map { group.contains($0) } == true
            || flyingPane.map { group.contains($0) } == true
            || (group.visible.last.map { splitBandWidth($0) < 310 } ?? false)
    }

    func compactSplitBand(_ id: Tab.ID) -> Bool {
        guard let group = stagePair, group.visible.contains(id), group.visible.count > 1 else { return false }
        return splitBandWidth(id) < 420
    }

    var canAddToSplit: Bool {
        guard let tab = active, !tab.isBlank, splitFits else { return false }
        return canHost(tab) || (pair(of: tab.id) != nil && pinPair(of: tab.id) == nil)
    }

    func requestSplitAdd() {
        guard canAddToSplit else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: .openSplitAdd, object: self)
        }
    }
}
