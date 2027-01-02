import AppKit
import SwiftUI
import Observation
import UniformTypeIdentifiers

struct NoteClip: Equatable {
    let text: String
    let url: String?
    let title: String

    /// ProseMirror content, with the source kept as a clickable link.
    var blocks: [[String: Any]] {
        if let url, text == url, let address = URL(string: url),
           ["http", "https"].contains(address.scheme?.lowercased() ?? "") {
            let link: [String: Any] = ["type": "text", "text": title.isEmpty ? url : title,
                                       "marks": [["type": "link", "attrs": ["href": url]]]]
            return [["type": "paragraph", "content": [link]]]
        }
        let lines = text.components(separatedBy: .newlines)
        let paragraphs: [[String: Any]] = lines.map { line in
            var block: [String: Any] = ["type": "paragraph"]
            if !line.isEmpty { block["content"] = [["type": "text", "text": line]] }
            return block
        }
        var result: [[String: Any]] = paragraphs.isEmpty ? [["type": "paragraph"]] : paragraphs
        if let url, let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased() ?? "") {
            let link: [String: Any] = ["type": "text", "text": title.isEmpty ? url : title,
                                       "marks": [["type": "link", "attrs": ["href": url]]]]
            result.append(["type": "paragraph", "content": [link]])
        }
        return [["type": "blockquote", "content": result]]
    }
}

struct NoteSlashState: Equatable {
    var x: CGFloat
    var y: CGFloat
    var labels: [String]
    var selected: Int
}

struct NoteDestination: Equatable {
    let id: UUID
    let title: String
}

enum NoteCaptureResult {
    case sent(Tab)
    case tooLarge
    case unavailable
    case failed
}

enum NoteImageAppendResult: String, Equatable {
    case sent
    case tooLarge
    case unavailable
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

/// Text files opened in Yab become editable note tabs. Markdown keeps its
/// formatting; other text formats enter as literal lines in the same editor.
struct TextNoteFile {
    enum ReadResult {
        case notText
        case tooLarge
        case tooManyLines
        case document(TextNoteFile)
    }

    let url: URL
    let contents: String
    let isMarkdown: Bool

    static let limitMessage = "Notes imports are limited to 1 MB and 20,000 lines."
    private static let maximumBytes = 1_048_576
    private static let maximumLines = 20_000

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx"]
    private static let textExtensions: Set<String> = [
        "txt", "text", "log", "csv", "tsv", "json", "jsonl", "ndjson", "yaml", "yml", "toml",
        "xml", "ini", "cfg", "conf", "properties", "env", "diff", "patch", "sh", "bash", "zsh",
        "fish", "js", "mjs", "cjs", "ts", "tsx", "jsx", "css", "swift", "py", "rb", "go", "rs",
        "java", "c", "h", "cc", "cpp", "hpp", "sql", "php", "pl", "r"
    ]

    static func read(_ url: URL) -> ReadResult {
        guard url.isFileURL else { return .notText }
        let ext = url.pathExtension.lowercased()
        let markdown = markdownExtensions.contains(ext)
        let type = UTType(filenameExtension: ext)
        guard markdown || textExtensions.contains(ext) || type?.conforms(to: .plainText) == true ||
                type?.conforms(to: .sourceCode) == true || type?.conforms(to: .json) == true ||
                type?.conforms(to: .xml) == true
        else { return .notText }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return .notText }
        guard size <= maximumBytes else { return .tooLarge }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .notText }
        guard data.count <= maximumBytes else { return .tooLarge }
        guard var contents = [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian,
                              .windowsCP1252, .isoLatin1].lazy.compactMap({ String(data: data, encoding: $0) }).first
        else { return .notText }

        var lineCount = 1
        var previousWasCarriageReturn = false
        for byte in contents.utf8 {
            if byte == 0x0D {
                lineCount += 1
                previousWasCarriageReturn = true
            } else if byte == 0x0A {
                if !previousWasCarriageReturn { lineCount += 1 }
                previousWasCarriageReturn = false
            } else {
                previousWasCarriageReturn = false
            }
            if lineCount > maximumLines { return .tooManyLines }
        }

        if contents.first == "\u{FEFF}" { contents.removeFirst() }
        return .document(TextNoteFile(url: url, contents: contents, isMarkdown: markdown))
    }

    @MainActor
    func makeNote() -> TabNote {
        guard !isMarkdown else { return TabNote(text: contents) }
        let normalized = contents.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs: [[String: Any]] = normalized.components(separatedBy: "\n").map { line in
            guard !line.isEmpty else { return ["type": "paragraph"] }
            return ["type": "paragraph", "content": [["type": "text", "text": line]]]
        }
        let document: [String: Any] = ["type": "doc", "content": paragraphs]
        guard let data = try? JSONSerialization.data(withJSONObject: document),
              let json = String(data: data, encoding: .utf8) else { return TabNote(text: contents) }
        let note = TabNote()
        note.changed(document: json, plain: normalized, html: "")
        return note
    }
}

@MainActor
@Observable
final class TabNote {
    private static let richPrefix = "yab-rtf-v1:"
    private static let documentPrefix = "yab-doc-v1:"
    /// Keep the encoded note small enough that SyncKit's sealed record stays
    /// below the sync server's 96 KiB per-record limit, with room for its
    /// other tab fields and the authenticated-encryption envelope.
    static let maximumSyncedDocumentBytes = 64 * 1024
    // Read the current content of notes saved with the former history format.
    private static let legacyPrefix = "yab-note-v2:"
    private struct LegacyStored: Decodable {
        var content: String
    }
    @ObservationIgnored var richData: Data?
    @ObservationIgnored var document: String?
    @ObservationIgnored var html: String?
    @ObservationIgnored weak var editor: NoteBridge?
    var activeFormats: Set<String> = []
    var slashMenu: NoteSlashState?
    var incomingClip: NoteClip?
    var text: String {
        didSet { if text != oldValue { edited?() } }
    }

    @ObservationIgnored var edited: (() -> Void)?
    /// The last version received from or published to the shared row.
    @ObservationIgnored var sharedVersion = ""

    init(text: String = "") {
        var text = text
        if text.hasPrefix(Self.legacyPrefix),
           let data = Data(base64Encoded: String(text.dropFirst(Self.legacyPrefix.count))),
           let stored = try? JSONDecoder().decode(LegacyStored.self, from: data) {
            text = stored.content
        }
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
        sharedVersion = saved
    }

    /// A shared row may change its other fields while this editor has
    /// unsaved work. Only replace a note that has not changed locally.
    func shouldTakeShared(_ incoming: String) -> Bool {
        let local = saved
        if incoming == local {
            sharedVersion = incoming
            return false
        }
        return local == sharedVersion && incoming != sharedVersion
    }

    var saved: String {
        if let document { return Self.documentPrefix + Data(document.utf8).base64EncodedString() }
        return richData.map { Self.richPrefix + $0.base64EncodedString() } ?? text
    }

    private static func plainText(_ node: [String: Any]) -> String {
        if let text = node["text"] as? String { return text }
        let children = (node["content"] as? [[String: Any]] ?? []).map(plainText)
        let type = node["type"] as? String
        let blocks = ["doc", "blockquote", "table", "tableRow", "tableCell", "tableHeader",
                      "bulletList", "orderedList", "taskList", "listItem", "taskItem"]
        return children.joined(separator: blocks.contains(type ?? "") ? "\n" : "")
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

    var name: String? {
        let first = text.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? nil : first
    }

    var title: String {
        name.map { String($0.prefix(60)) } ?? "New Note"
    }

    func append(_ clip: NoteClip, scroll: Bool = false) {
        if let editor, editor.ready {
            editor.append(clip, scroll: scroll)
            return
        }
        if let richData,
           let existing = try? NSAttributedString(data: richData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let result = NSMutableAttributedString(attributedString: existing)
            let paragraph = NSMutableParagraphStyle()
            paragraph.headIndent = 18
            paragraph.firstLineHeadIndent = 18
            result.append(NSAttributedString(string: "\n" + clip.text + "\n", attributes: [.paragraphStyle: paragraph]))
            if let url = clip.url, let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased() ?? "") {
                result.append(NSAttributedString(string: clip.title.isEmpty ? url : clip.title,
                                                 attributes: [.link: address, .paragraphStyle: paragraph]))
            }
            if let data = try? result.data(from: NSRange(location: 0, length: result.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                self.richData = data
                text = result.string
            }
            return
        }
        appendBlocks(clip.blocks)
    }

    /// Append plain paragraphs without replacing the note's existing formatting.
    func appendText(_ addition: String) {
        if let richData,
           let existing = try? NSAttributedString(data: richData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let result = NSMutableAttributedString(attributedString: existing)
            result.append(NSAttributedString(string: "\n" + addition))
            if let data = try? result.data(from: NSRange(location: 0, length: result.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                self.richData = data
                text = result.string
            }
            return
        }
        let blocks: [[String: Any]] = addition.components(separatedBy: .newlines).map { line in
            var block: [String: Any] = ["type": "paragraph"]
            if !line.isEmpty { block["content"] = [["type": "text", "text": line]] }
            return block
        }
        appendBlocks(blocks)
    }

    /// Store a capture as an embedded PNG in the note document if the note
    /// will still fit in one sync record.
    @discardableResult
    func appendImage(_ data: Data, alt: String, sourceURL: String? = nil, sourceLabel: String? = nil,
                     completion: ((NoteImageAppendResult) -> Void)? = nil) -> Bool {
        guard !data.isEmpty, data.count <= Self.maximumSyncedDocumentBytes else { return false }
        let source = "data:image/png;base64," + data.base64EncodedString()
        var imageAttrs: [String: Any] = [
            "src": source,
            "alt": alt,
            "width": 72,
            "align": "left",
        ]
        if let sourceURL, !sourceURL.isEmpty { imageAttrs["sourceURL"] = sourceURL }
        if let sourceLabel, !sourceLabel.isEmpty { imageAttrs["sourceLabel"] = sourceLabel }
        let blocks: [[String: Any]] = [[
            "type": "paragraph",
            "content": [["type": "noteImage", "attrs": imageAttrs]]
        ], ["type": "paragraph"]]

        let startingText: String
        if let richData,
           let existing = try? NSAttributedString(data: richData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            startingText = existing.string
        } else {
            startingText = text
        }
        guard let candidate = appendedDocument(blocks, startingText: startingText),
              Self.fitsSyncRecord(candidate.json) else { return false }

        if let editor, editor.ready {
            editor.appendImage(source, alt: alt, sourceURL: sourceURL, sourceLabel: sourceLabel) { result in completion?(result) }
        } else {
            if richData != nil {
                self.richData = nil
                text = startingText
            }
            changed(document: candidate.json, plain: Self.plainText(candidate.object), html: "")
            completion?(.sent)
        }
        return true
    }

    private func appendBlocks(_ blocks: [[String: Any]]) {
        guard let candidate = appendedDocument(blocks, startingText: text) else { return }
        changed(document: candidate.json, plain: Self.plainText(candidate.object), html: "")
    }

    private func appendedDocument(_ blocks: [[String: Any]], startingText: String) -> (object: [String: Any], json: String)? {
        var doc: [String: Any]
        if let document, let data = document.data(using: .utf8),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            doc = existing
        } else if startingText.isEmpty {
            doc = ["type": "doc"]
        } else {
            // Until the first editor update, the original text is Markdown.
            // Keep it intact in the first block for the editor's parser.
            // Appended paragraphs and clips are already literal document nodes.
            let source: [String: Any] = ["type": "paragraph", "content": [["type": "text", "text": startingText]]]
            doc = ["type": "doc", "yabMarkdown": true, "content": [source]]
        }
        doc["content"] = (doc["content"] as? [[String: Any]] ?? []) + blocks
        guard let data = try? JSONSerialization.data(withJSONObject: doc),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return (doc, json)
    }

    private static func fitsSyncRecord(_ document: String) -> Bool {
        let documentBase64Bytes = ((document.utf8.count + 2) / 3) * 4
        return documentPrefix.utf8.count + documentBase64Bytes <= maximumSyncedDocumentBytes
    }
}


extension Browser {
    func noteDestinations(for source: Tab) -> [NoteDestination] {
        guard windowPurpose == .normal || windowPurpose == .privateOnly else { return [] }
        return tabs.compactMap { tab in
            guard tab.shy == source.shy, let note = tab.note else { return nil }
            return NoteDestination(id: tab.id, title: note.title)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    @discardableResult
    func sendCaptureToNote(_ data: Data, alt: String, sourceURL: String?, sourceLabel: String?,
                           from source: Tab, to id: UUID, completion: @escaping (NoteCaptureResult) -> Void) {
        guard !data.isEmpty,
              noteDestinations(for: source).contains(where: { $0.id == id }),
              let destination = tabs.first(where: { $0.id == id }),
              let note = destination.note else { completion(.unavailable); return }
        guard note.appendImage(data, alt: alt, sourceURL: sourceURL, sourceLabel: sourceLabel, completion: { result in
            switch result {
            case .sent: completion(.sent(destination))
            case .tooLarge: completion(.tooLarge)
            case .unavailable: completion(.failed)
            }
        }) else {
            completion(.tooLarge)
            return
        }
    }

    func sendToNote(_ text: String, from source: Tab, link: Bool, to id: UUID) {
        guard noteDestinations(for: source).contains(where: { $0.id == id }),
              let destination = tabs.first(where: { $0.id == id })?.note,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        destination.append(NoteClip(text: text, url: link ? text : source.address?.absoluteString,
                                    title: link ? text : source.title))
    }

    func sendPageToNote() {
        guard let source = active, !source.hasNativePage, !source.isBlank else { return }
        selectionCommands.peek(on: source) { [weak self, weak source] selection in
            guard let self, let source else { return }
            if let selection {
                self.sendToNote(selection.text, from: source, link: false)
            } else if let url = source.address, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                self.sendToNote(url.absoluteString, from: source, link: true)
            }
        }
    }

    /// Choose a destination without taking the source page out of its split.
    func sendToNote(_ text: String, from source: Tab, link: Bool) {
        guard windowPurpose == .normal || windowPurpose == .privateOnly,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let notes = noteDestinations(for: source)
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 28), pullsDown: false)
        picker.addItem(withTitle: "New Note")
        for note in notes { picker.addItem(withTitle: note.title) }
        let alert = NSAlert()
        alert.messageText = "Send to Note"
        alert.addButton(withTitle: "Send")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = picker
        let clip = NoteClip(text: text, url: link ? text : source.address?.absoluteString,
                            title: link ? text : source.title)
        let send: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let index = picker.indexOfSelectedItem - 1
            if index >= 0 && index < notes.count {
                self.sendToNote(text, from: source, link: link, to: notes[index].id)
            } else {
                self.newNote(markdown: "")?.note?.append(clip)
            }
        }
        if let window = BrowserWindows.shared.window(for: self) ?? Links.window {
            alert.beginSheetModal(for: window, completionHandler: send)
        } else { send(alert.runModal()) }
    }
    /// Receiving a row must not reload the editor for a metadata change
    /// or replace edits still waiting for the session writer.
    @discardableResult
    func takeNote(_ text: String?, at url: URL, into tab: Tab) -> Bool {
        guard NotePage.matches(url) else { return false }
        if let text, tab.note?.shouldTakeShared(text) ?? true {
            installNote(TabNote(text: text), on: tab)
        }
        return tab.note != nil
    }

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
        guard splitFits, canHost(page) || pair(of: page.id) != nil,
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
