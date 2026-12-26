import AppKit
import MailCore

/// A layout for one Space. Keep addresses in memory only. The native
/// receipt holds tab IDs and geometry, never a meeting link or page title.
@MainActor
struct AgentTiles {
    static let layouts: [String: TilePattern] = [
        "grid": .grid, "columns": .columns, "rows": .rows,
        "left": .left, "right": .right, "top": .top, "bottom": .bottom
    ]

    let space: UUID
    let layout: String
    let pattern: TilePattern
    let at: Date?
    let meetingStart: Date?
    let show: Bool
    private let ids: [String]
    private let urls: [URL]
    private let signIn: UUID
    private var requestedPages: [UUID: String] = [:]

    init(target: String, arguments: [String: NativeValue], browser: Browser, now: Date = Date()) throws {
        guard let id = UUID(uuidString: target), browser.spaces.contains(where: { $0.id == id }),
              id != Space.mailID else { throw NativeFailure("not_found", "Choose a browsing Space") }
        space = id
        signIn = Spaces.signIn(of: id)
        ids = arguments["tabs"]?.any as? [String] ?? []
        let addresses = arguments["urls"]?.any as? [String] ?? []
        let count = ids.count + addresses.count
        guard ids.isEmpty != addresses.isEmpty, (2...4).contains(count),
              let name = arguments["layout"]?.any as? String, let chosen = Self.layouts[name],
              TilePattern.available(count).contains(chosen) else {
            throw NativeFailure("invalid_arguments", "Supply either tab IDs or web addresses and a layout for that many pages")
        }
        layout = name
        pattern = chosen
        urls = try addresses.map { text in
            guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host()?.isEmpty == false, url.user == nil, url.password == nil, !MailPage.isMail(url) else {
                throw NativeFailure("invalid_arguments", "Use web addresses without embedded credentials")
            }
            return url
        }
        guard Set(urls).count == urls.count else { throw NativeFailure("invalid_arguments", "Use distinct pages") }
        func moment(_ key: String) throws -> Date? {
            guard let text = arguments[key]?.any as? String else { return nil }
            guard let date = try? Date(text, strategy: .iso8601) else {
                throw NativeFailure("invalid_arguments", "Use an ISO 8601 date and time with a time zone for \(key)")
            }
            return date
        }
        at = try moment("at")
        meetingStart = try moment("meetingStart")
        if let at, !(0...86400).contains(at.timeIntervalSince(now)) {
            throw NativeFailure("invalid_arguments", "Schedule the layout within the next 24 hours")
        }
        show = arguments["show"]?.any as? Bool ?? false
    }

    /// The person may have navigated an existing tab after approving it.
    /// Never substitute the new page, even if the short ID still matches.
    mutating func bind(_ pages: [Tab?]) {
        guard !ids.isEmpty else { return }
        for case let page? in pages {
            requestedPages[page.id] = (page.pending ?? page.address)?.absoluteString ?? ""
        }
    }

    /// A moved occurrence is a different request, even for a recurring
    /// meeting with the same link. Check again when the scheduled time comes.
    func checkMeeting(_ meetings: [Meeting], first: URL?, now: Date) throws {
        guard let meetingStart else { return }
        guard let first, meetings.contains(where: {
            $0.start == meetingStart && $0.link == first && $0.end > now
        }) else { throw NativeFailure("conflict", "The meeting moved, ended, or is no longer on the calendar") }
    }

    // Resolve the whole batch before creating any pages. A foreign tab or
    // an ambiguous short ID must never substitute a neighboring tab.
    func resolve(in browser: Browser, session: Agents.Session) throws -> [Tab?] {
        guard !browser.privateBrowsing, !browser.blank, space != Space.mailID,
              browser.spaces.contains(where: { $0.id == space }), Spaces.signIn(of: space) == signIn,
              !browser.splitBook.frozen, !browser.splitting, !browser.splitHeld else {
            throw NativeFailure("conflict", "This window or Space is no longer available for tiling")
        }
        let here = space == browser.spaceID
        if !here && browser.parked[space] == nil { browser.parked[space] = browser.loadRow(space) }
        let row = here ? browser.tabs : browser.parked[space]?.tabs ?? []
        let pairs = here ? browser.pairs : browser.parked[space]?.pairs ?? []
        let grant = Agents.shared.assistant(of: session.id)
        if session.assistantID != nil && grant == nil {
            throw NativeFailure("refused", "The assistant no longer has access")
        }
        if let grant, grant.allSpaces != true && grant.selectedSpace(in: browser.spaces) != space {
            throw NativeFailure("refused", "The Space is outside this assistant's access")
        }
        let pages: [Tab?]
        if urls.isEmpty {
            pages = try ids.map { id in
                let matches = row.filter { $0.id.uuidString == id || Bench.short($0) == id }
                guard matches.count == 1 else { throw NativeFailure("not_found", "Choose tabs from the target Space") }
                return matches.first
            }
        } else {
            pages = urls.map { url in row.first { !$0.bench && !$0.shy && ($0.pending ?? $0.address) == url } }
        }
        let found = pages.compactMap { $0 }
        guard Set(found.map(\.id)).count == found.count else { throw NativeFailure("invalid_arguments", "Use distinct tabs") }
        for (index, page) in pages.enumerated() {
            let url = urls.isEmpty ? (page?.pending ?? page?.address) : urls[index]
            if let grant, Assistants.shared.refusal(grant, url: url) != nil {
                throw NativeFailure("refused", "A page is outside this assistant's access")
            }
            guard let page else { continue }
            if !requestedPages.isEmpty, requestedPages[page.id] != (url?.absoluteString ?? "") {
                throw NativeFailure("conflict", "One of the requested pages changed")
            }
            guard !page.shy, !page.onCall, page.everywhere == nil, page.agent == nil,
                  browser.canTile(page, pairs: pairs), Agents.shared.stoppedOnTab(page, session: session.id) == nil else {
                throw NativeFailure("conflict", "One of these tabs cannot be tiled")
            }
        }
        if let group = Self.group(in: browser, space: space), Set(group.ids) != Set(found.map(\.id)) {
            throw NativeFailure("conflict", "Separate the existing tiles in this Space first")
        }
        if meetingStart != nil {
            let first = urls.first ?? pages[0]?.pending ?? pages[0]?.address
            try checkMeeting(Meetings.shared.list, first: first, now: Date())
        }
        return pages
    }

    func apply(_ pages: [Tab?], in browser: Browser) {
        let tabs: [Tab] = pages.enumerated().map { index, existing in
            if let existing { return existing }
            let tab = Tab(configuration: Web.configuration(store: Spaces.store(for: space)))
            browser.prepare(tab)
            tab.restore(url: urls[index], title: urls[index].host() ?? "")
            return tab
        }
        let added = zip(pages, tabs).compactMap { $0.0 == nil ? $0.1 : nil }
        if !added.isEmpty {
            if space == browser.spaceID {
                browser.lay(browser.tabs + added)
                browser.writeSession(now: true)
            } else if var row = browser.parked[space] {
                row.tabs.append(contentsOf: added)
                browser.parked[space] = row
                browser.writeRow(row.tabs, active: row.active, space: space, pairs: row.pairs, now: true)
            }
        }
        var group = TabTiles(ids: tabs.map(\.id))
        group.pattern = pattern
        if let previous = Self.group(in: browser, space: space), previous.ids == group.ids, previous.pattern == pattern {
            group = previous
        }
        browser.placeTiles(group, in: space)
        guard browser.spaceID == space else { return }
        if show { browser.select(tabs[0]) }
        if let active = browser.active, browser.showingTiles { browser.wakePartner(of: active) }
    }

    static func group(in browser: Browser, space: UUID) -> TabTiles? {
        space == browser.spaceID ? browser.tiles : browser.parked[space]?.tiles
    }

    static func state(in browser: Browser, space: UUID) -> NativeValue {
        guard let group = group(in: browser, space: space) else { return .null }
        return .object(["tabs": .array(group.ids.map { .string($0.uuidString) }),
                        "layout": .string(group.pattern.rawValue),
                        "shares": .object(Dictionary(uniqueKeysWithValues: group.shares.map { (String($0.key), .number(Double($0.value))) }))])
    }

    static func restore(_ state: NativeValue, in browser: Browser, space: UUID) throws {
        if state == .null { browser.placeTiles(nil, in: space); return }
        guard case .object(let values) = state, case .array(let ids) = values["tabs"],
              case .string(let name) = values["layout"], let pattern = TilePattern(rawValue: name),
              case .object(let shares) = values["shares"] else { throw NativeFailure("conflict", "The old layout is unavailable") }
        var group = TabTiles(ids: ids.compactMap { UUID(uuidString: $0.any as? String ?? "") })
        group.pattern = pattern
        for (key, value) in shares {
            if let index = Int(key), case .number(let share) = value { group.shares[index] = CGFloat(share) }
        }
        browser.placeTiles(group, in: space)
    }
}
