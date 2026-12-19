import Foundation
import Testing
@testable import Fast

@MainActor
struct RecentCapturesTests {
    private func folder(_ check: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("yab-captures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await check(folder)
    }

    @discardableResult
    private func make(_ name: String, in folder: URL, marked: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        if marked {
            let value = Data("1".utf8)
            _ = value.withUnsafeBytes { setxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, value.count, 0, 0) }
        }
        return url
    }

    @Test func onlyScreenshotsAndScreenRecordingsAreTakenFromAFolder() async throws {
        try await folder { folder in
            try make("Screenshot 2026-11-30 at 10.00.00.png", in: folder)
            try make("Screen Recording 2026-11-30 at 10.01.00.mov", in: folder)
            try make("window.png", in: folder, marked: true)
            try make("notes.txt", in: folder)
            try make("photo.png", in: folder)
            let found = RecentCaptures.latest(in: [(folder, "Desktop")])
            #expect(Set(found.map(\.name)) == ["Screenshot 2026-11-30 at 10.00.00.png", "Screen Recording 2026-11-30 at 10.01.00.mov", "window.png"])
            #expect(found.allSatisfy { $0.from.isEmpty && $0.stillThere })
            #expect(RecentCaptures.latest(in: [(folder, "Desktop")], most: 2).count == 2)
        }
    }

    @Test func capturesAreListedAmongTheDownloadsByDateAndOnlyOnce() {
        let now = Date()
        func keep(_ name: String, _ minutes: Double, from: String = "") -> Keep {
            Keep(name: name, from: from, path: "/tmp/" + name, date: now.addingTimeInterval(-minutes * 60))
        }
        let downloads = [keep("report.pdf", 5, from: "example.com"), keep("Screenshot.png", 20, from: "example.com"), keep("old.zip", 90, from: "example.com")]
        let captures = [keep("Screenshot now.png", 1), keep("Screenshot.png", 20), keep("Screen Recording.mov", 30)]
        let files = RecentCaptures.merged(downloads, captures)
        #expect(files.map(\.name) == ["Screenshot now.png", "report.pdf", "Screenshot.png", "Screen Recording.mov", "old.zip"])
        #expect(files.first { $0.name == "Screenshot.png" }?.from == "example.com")
        #expect(RecentCaptures.merged(downloads, []) == downloads)
    }

    @Test func aScreenshotAloneGivesTheDownloadsButtonSomethingToShow() async throws {
        try await folder { folder in
            let windowID = UUID(), browser = Browser(windowID: windowID)
            defer {
                browser.dozing?.invalidate()
                browser.stuck.timer?.invalidate()
                browser.pressure?.cancel()
                try? FileManager.default.removeItem(at: Store.file("session-window-\(windowID.uuidString).json"))
            }
            let hoard = browser.hoard
            let downloads = browser.loot.kept
            #expect(hoard.captures.isEmpty)
            try make("Screenshot 2026-11-30 at 10.00.00.png", in: folder)
            hoard.lookForCaptures(in: [(folder, "Desktop")])
            for _ in 0..<100 where hoard.captures.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
            #expect(hoard.captures.map(\.name) == ["Screenshot 2026-11-30 at 10.00.00.png"])
            #expect(hoard.anything)
            #expect(hoard.files.count == downloads.count + 1)
            // The downloads' own memory is not written to.
            #expect(browser.loot.kept == downloads)
        }
    }
}
