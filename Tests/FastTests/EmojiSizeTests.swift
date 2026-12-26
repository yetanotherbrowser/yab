import AppKit
import Testing
import WebKit
@testable import Fast

@MainActor @Suite(.serialized)
struct EmojiSizeTests {
    // The pictures as Twemoji writes them, before the page's own rule for
    // them has arrived, then with rules and attributes that must still win.
    @Test func anEmojiPictureStandsAtTheTextSizeUntilThePageSizesIt() async throws {
        _ = NSApplication.shared
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        web.configuration.userContentController.addUserScript(WKUserScript(
            source: PageScript.load("emoji-size"), injectionTime: .atDocumentStart, forMainFrameOnly: false))
        web.loadHTMLString("""
        <!doctype html><style>body { font-size: 16px } img.sized { width: 24px; height: 24px }</style>
        <img id="bare" class="emoji" src="/72x72/1f600.png">
        <img id="page" class="emoji sized" src="/72x72/1f600.png">
        <img id="attributes" class="emoji" width="40" height="40" src="/72x72/1f600.png">
        """, baseURL: URL(string: "https://page.example.test/")!)
        let measure = "['bare','page','attributes'].map(id => { const e = document.getElementById(id); return e ? e.offsetWidth : 0 }).join()"
        var widths = ""
        _ = try await Loaded.until(30, every: .milliseconds(50)) {
            widths = (try? await web.evaluateJavaScript(measure)) as? String ?? ""
            return widths == "16,24,40"
        }
        #expect(widths == "16,24,40")
    }
}
