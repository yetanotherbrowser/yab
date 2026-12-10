import Foundation
import YabStore

// The Mac's own screenshots and screen recordings, for the downloads
// button's files: they come up with the downloads, newest first. They are
// found the way Files' Recent finds them (RecentFiles, Captures) and never
// enter the Loot, which stays the memory of what was downloaded.

enum RecentCaptures {
    /// Whether the Mac's folders are read at all. A test world without a
    /// home of its own shows no captures instead of the Mac's real ones.
    static var reads: Bool { !Store.testing || RecentFiles.standIn != nil }

    /// The newest captures in these folders and among those Spotlight
    /// found, each as a kept file that came from no site. Four: as many
    /// files as the stack shows (HoardStack.most).
    static func latest(in folders: [(URL, String)], spotted: [URL] = [], most: Int = 4) -> [Keep] {
        RecentFiles.look(in: folders, kept: [], spotted: spotted)
            .filter(\.capture)
            .sorted { $0.added > $1.added }
            .prefix(most)
            .map { Keep(name: $0.name, from: "", path: $0.url.path, date: $0.added) }
    }

    /// Downloads and captures in one list, newest first. A capture that is
    /// also a download is listed once, as the download.
    static func merged(_ downloads: [Keep], _ captures: [Keep]) -> [Keep] {
        guard !captures.isEmpty else { return downloads }
        let known = Set(downloads.map(\.path))
        return (downloads + captures.filter { !known.contains($0.path) }).sorted { $0.date > $1.date }
    }
}
