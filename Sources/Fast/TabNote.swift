import AppKit
import SwiftUI
import Observation

struct NoteSlashState: Equatable {
    var x: CGFloat
    var y: CGFloat
    var labels: [String]
    var selected: Int
}

/// A note has its own tab identity. Its address is local and never loaded by a web engine.
enum NotePage {
    static func url(_ id: UUID) -> URL {
        URL(string: "yab-note://note/\(id.uuidString)")!
    }

    static func matches(_ url: URL?) -> Bool {
        url?.scheme == "yab-note" && url?.host == "note"
    }
}

@MainActor
@Observable
final class TabNote {
    private static let richPrefix = "yab-rtf-v1:"
    private static let documentPrefix = "yab-doc-v1:"
    @ObservationIgnored var richData: Data?
    @ObservationIgnored var document: String?
    @ObservationIgnored var html: String?
    @ObservationIgnored weak var editor: NoteBridge?
    var activeFormats: Set<String> = []
    var slashMenu: NoteSlashState?
    var text: String {
        didSet { if text != oldValue { edited?() } }
    }

    @ObservationIgnored var edited: (() -> Void)?

    init(text: String = "") {
        if text.hasPrefix(Self.documentPrefix),
           let data = Data(base64Encoded: String(text.dropFirst(Self.documentPrefix.count))),
           let json = String(data: data, encoding: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            document = json
            self.text = Self.plainText(object)
        } else if text.hasPrefix(Self.richPrefix),
           let data = Data(base64Encoded: String(text.dropFirst(Self.richPrefix.count))),
           let contents = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            self.text = contents.string
            richData = data
        } else {
            self.text = text
        }
    }

    var saved: String {
        if let document { return Self.documentPrefix + Data(document.utf8).base64EncodedString() }
        return richData.map { Self.richPrefix + $0.base64EncodedString() } ?? text
    }

    private static func plainText(_ node: [String: Any]) -> String {
        if let text = node["text"] as? String { return text }
        let children = (node["content"] as? [[String: Any]] ?? []).map(plainText)
        let type = node["type"] as? String
        return children.joined(separator: type == "doc" || type == "table" || type == "bulletList" || type == "orderedList" || type == "taskList" ? "\n" : "")
    }

    var initialContent: [String: String] {
        if let document { return ["doc": document] }
        if let richData,
           let rich = try? NSAttributedString(data: richData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil),
           let data = try? rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.html]),
           let html = String(data: data, encoding: .utf8) { return ["html": html] }
        return ["text": text]
    }

    func changed(document: String, plain: String, html: String) {
        self.document = document
        self.html = html
        richData = nil
        if text != plain { text = plain } else { edited?() }
    }

    var title: String {
        let first = text.split(whereSeparator: \.isNewline).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? "New Note" : String(first.prefix(60))
    }
}


extension Browser {
    /// Connect the editor to the tab's title and the session writer.
    func installNote(_ note: TabNote, on tab: Tab) {
        tab.installNote(note)
        note.edited = { [weak self, weak tab] in
            guard let self, let tab else { return }
            tab.updateNoteTitle()
            self.rememberSession()
        }
    }

    func newNote() {
        _ = newNote(markdown: "")
    }

    @discardableResult
    func newNote(markdown: String) -> Tab? {
        guard windowPurpose == .normal || windowPurpose == .privateOnly else { return nil }
        let shy = privateBrowsing
        let tab = Tab(shy: shy, configuration: shy ? Web.configuration(shy: true) : configuration(for: NotePage.url(UUID())))
        prepare(tab)
        installNote(TabNote(text: markdown), on: tab)
        putNoteInRow(tab)
        return tab
    }

    /// Create an ordinary note tab and pair it with the current page.
    func splitNote(beside page: Tab) {
        guard splitFits, pair(of: page.id) == nil, canHost(page),
              tabs.contains(where: { $0 === page }),
              windowPurpose == .normal || windowPurpose == .privateOnly else { return }
        let shy = privateBrowsing
        let tab = Tab(shy: shy, configuration: shy ? Web.configuration(shy: true) : configuration(for: NotePage.url(UUID())))
        prepare(tab)
        installNote(TabNote(), on: tab)
        var row = tabs
        let index = row.firstIndex(where: { $0 === page }) ?? row.count - 1
        row.insert(tab, at: min(index + 1, row.count))
        lay(row)
        if canCarry(tab, beside: page) { split(tab, with: page) } else { select(tab) }
        rememberSession()
    }

    private func putNoteInRow(_ tab: Tab) {
        let at = Browser.askedLanding(count: tabs.count, keptEnd: keptEnd, strip: !prefs.sidebar)
        var row = tabs
        row.insert(tab, at: at)
        lay(row)
        select(tab)
        rememberSession()
    }
}
