import Foundation
import SyncKit
import Testing
@testable import Fast

@MainActor
struct NoteAppendTests {
    private func document(_ note: TabNote) throws -> [String: Any] {
        let json = try #require(note.initialContent["doc"])
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    @Test func markdownSurvivesAppendCaptureAndReopenBeforeFirstEdit() throws {
        let markdown = "# Title\n\n**bold**"
        let note = TabNote(text: markdown)
        let literal = "# Plain **text**"
        note.appendText(literal)
        let reopened = TabNote(text: note.saved)
        #expect(reopened.text == markdown + "\n" + literal)
        reopened.append(NoteClip(text: "Quote", url: "https://example.com", title: "Source"))
        let doc = try document(TabNote(text: reopened.saved))
        #expect(doc["yabMarkdown"] as? Bool == true)
        let blocks = try #require(doc["content"] as? [[String: Any]])
        #expect(blocks.compactMap { $0["type"] as? String } == ["paragraph", "paragraph", "blockquote"])
        let texts = blocks.compactMap { ($0["content"] as? [[String: Any]])?.first?["text"] as? String }
        #expect(texts == [markdown, literal])
        #expect(reopened.text.hasSuffix("\nQuote\nSource"))
    }

    @Test func emptyAndEditedNotesKeepLiteralTextAndExistingMarks() throws {
        let note = TabNote()
        note.appendText("# plain")
        let first = try document(note)
        #expect(first["yabMarkdown"] == nil)
        #expect(note.text == "# plain")
        let json = #"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"**literal**","marks":[{"type":"italic"}]}]}]}"#
        note.changed(document: json, plain: "**literal**", html: "")
        note.appendText("another\nparagraph")
        let doc = try document(TabNote(text: note.saved))
        #expect(doc["yabMarkdown"] == nil)
        let blocks = try #require(doc["content"] as? [[String: Any]])
        #expect(blocks.count == 3)
        let original = try #require((blocks.first?["content"] as? [[String: Any]])?.first)
        #expect(original["text"] as? String == "**literal**")
        #expect((original["marks"] as? [[String: String]])?.first?["type"] == "italic")
    }

    @Test func screenshotImagesStayWithinOneSyncRecord() throws {
        SyncShapes.register()
        let note = TabNote(text: "Draft")
        #expect(note.appendImage(Data(repeating: 0x5a, count: 34_000), alt: "Screenshot"))
        let entry = Session.Entry(url: NotePage.url(UUID()).absoluteString, title: "Draft", kept: true,
                                  id: "note-with-image", note: note.saved)
        let space = UUID()
        let fields = SyncShapes.rows([space: Session.Shape(tabs: [entry], active: 0)], orders: [:]).tabs
        let journal = try Journal(path: nil, device: "note-image-test")
        try journal.reconcile(SyncShapes.tab, fields)
        let record = try #require(journal.all(SyncShapes.tab).first)
        let sealed = try Seal.make().seal(record)
        #expect(sealed.base64EncodedString().utf8.count < 96 * 1024)
    }

    @Test func anImageThatWouldBreakNoteSyncIsRejectedWithoutChangingTheNote() throws {
        let note = TabNote(text: "Keep this draft")
        let before = note.saved
        #expect(!note.appendImage(Data(repeating: 0x5a, count: 80_000), alt: "Too large"))
        #expect(note.saved == before)
        #expect(note.text == "Keep this draft")
    }
}
