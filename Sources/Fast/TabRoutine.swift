import SwiftUI

/// The routine editor has a local address while it is open in a split.
enum RoutinePage {
    static func url(for page: URL?) -> URL {
        var parts = URLComponents()
        parts.scheme = "yab-routine"
        parts.host = "new"
        parts.queryItems = [URLQueryItem(name: "id", value: Routines.newID("new"))]
        if let page, ["http", "https"].contains(page.scheme?.lowercased() ?? "") {
            parts.queryItems?.append(URLQueryItem(name: "page", value: page.absoluteString))
        }
        return parts.url!
    }

    static func matches(_ url: URL?) -> Bool {
        url?.scheme == "yab-routine" && url?.host == "new"
    }

    static func sheet(for url: URL) -> RoutineEditing.Sheet {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let id = items.first { $0.name == "id" }?.value ?? Routines.newID("new")
        let page = items.first { $0.name == "page" }?.value
        let routine = Routine(id: id, when: "weekdays 9:00", prompt: "", last: nil, tabs: page.map { [$0] })
        return RoutineEditing.Sheet(routine: routine, isNew: true)
    }
}

extension Browser {
    func splitRoutine(beside page: Tab) {
        guard splitFits, canHost(page) || pair(of: page.id) != nil,
              tabs.contains(where: { $0 === page }),
              windowPurpose == .normal || windowPurpose == .privateOnly else { return }
        let url = RoutinePage.url(for: page.address)
        let shy = privateBrowsing
        let tab = Tab(shy: shy, configuration: shy ? Web.configuration(shy: true) : configuration(for: url))
        prepare(tab)
        tab.installRoutine(url)
        var row = tabs
        let index = row.firstIndex(where: { $0 === page }) ?? row.count - 1
        row.insert(tab, at: min(index + 1, row.count))
        lay(row)
        if canCarry(tab, beside: page) {
            // Match the chat column's width in the same room. The pair's
            // usual minimum widths still apply in a narrow window.
            let room = splitBook.room
            let share = room > Pair.gap ? Pair.held(1 - chatWidth / (room - Pair.gap), in: room) : 0.5
            split(tab, with: page, initialShare: share)
        } else { select(tab) }
        rememberSession()
    }
}

struct RoutineSplitPage: View {
    let browser: Browser
    let tab: Tab
    let sheet: RoutineEditing.Sheet
    var bandHeight: CGFloat
    @AppStorage(SplitCrossAction.key, store: Store.settings) private var splitCross = SplitCrossAction.remove.rawValue
    private var splitCrossAction: SplitCrossAction { SplitCrossAction(rawValue: splitCross) ?? .remove }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                SplitBandHandle(tab: tab, browser: browser)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .leading) { SplitGrip().allowsHitTesting(false) }
                Text("New Routine")
                    .font(.system(size: 13, weight: .semibold))
                    .allowsHitTesting(false)
                HStack {
                    Spacer()
                    Button { browser.minimizePane(tab.id) } label: { Symbol("minus", size: 14) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Minimize split pane")
                    Button {
                        if browser.side(of: tab.id) != .whole { browser.splitCross(tab.id) }
                        else { close() }
                    } label: { Symbol("xmark", size: 14) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(browser.side(of: tab.id) != .whole ? splitCrossAction.title : "Close routine")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: bandHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.ink.opacity(0.06)).frame(height: 1) }
            RoutineEditor(browser: browser, sheet: sheet, editor: tab.routineDraft, onClose: close)
        }
        .background { ChatColumnGround(browser: browser) }
        .modifier(ChatColumnScheme(browser: browser))
    }

    private func close() {
        Routines.shared.cancelDraft(sheet.routine.id)
        browser.close(tab)
    }
}
