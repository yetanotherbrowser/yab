import Darwin
import Foundation
import Testing
import YabStore

struct LaunchJournalTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yab-launch-journal-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func row(_ index: Int, event: String = "core.child.renderer", pad: Int = 0) -> String {
        let extra = pad > 0 ? ",\"pad\":\"" + String(repeating: "x", count: pad) + "\"" : ""
        return "{\"event\":\"\(event)\",\"seq\":\(index)\(extra)}\n"
    }

    private static func appendOAppend(_ text: String, to file: URL) {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        precondition(fd >= 0)
        defer { close(fd) }
        let bytes = Array(text.utf8)
        bytes.withUnsafeBytes { ptr in
            let written = write(fd, ptr.baseAddress, ptr.count)
            precondition(written == ptr.count)
        }
    }

    private static func parseRows(in file: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: file)
        let text = String(decoding: data, as: UTF8.self)
        guard !text.isEmpty else { return [] }
        #expect(text.hasSuffix("\n"))
        return try text.split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast()
            .map { line in
                let obj = try JSONSerialization.jsonObject(with: Data(line.utf8))
                return try #require(obj as? [String: Any])
            }
    }

    @Test func trimsOversizedFileAtLineBoundaryKeepingNewestRows() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("launches.jsonl")

        var content = ""
        for i in 0..<200 { content += Self.row(i, pad: 40) }
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        let originalSize = content.utf8.count
        let maxBytes = 4_000
        let keepBytes = 2_000
        #expect(originalSize > maxBytes)

        let trimmed = LaunchJournal.trim(file: file, maxBytes: maxBytes, keepBytes: keepBytes)
        #expect(trimmed)

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let newSize = try #require((attrs[.size] as? NSNumber)?.intValue)
        #expect(newSize > 0)
        #expect(newSize <= keepBytes)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let rows = try Self.parseRows(in: file)
        #expect(!rows.isEmpty)
        let seqs = rows.compactMap { $0["seq"] as? Int }
        #expect(seqs.count == rows.count)
        // Newest rows are kept contiguously through the last row.
        #expect(seqs.last == 199)
        #expect(seqs.first! > 0)
        #expect(seqs == Array(seqs.first!...199))
    }

    @Test func exactLineBoundaryKeepsFullTail() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("launches.jsonl")

        // Every row is identical length so keepBytes lands right on a newline boundary.
        let oneRow = "{\"event\":\"a\",\"seq\":100}\n"
        let rowLen = oneRow.utf8.count
        var content = ""
        for i in 100..<120 { content += "{\"event\":\"a\",\"seq\":\(i)}\n" }
        try Data(content.utf8).write(to: file)

        let keepBytes = rowLen * 5
        let trimmed = LaunchJournal.trim(file: file, maxBytes: rowLen * 10, keepBytes: keepBytes)
        #expect(trimmed)

        let rows = try Self.parseRows(in: file)
        let seqs = rows.compactMap { $0["seq"] as? Int }
        #expect(seqs == [115, 116, 117, 118, 119])
    }

    @Test func leavesSmallFileUntouched() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("launches.jsonl")

        let content = Self.row(1) + Self.row(2)
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        var before = stat()
        #expect(lstat(file.path, &before) == 0)

        let trimmed = LaunchJournal.trim(file: file, maxBytes: 1_024, keepBytes: 512)
        #expect(!trimmed)

        var after = stat()
        #expect(lstat(file.path, &after) == 0)
        #expect(before.st_ino == after.st_ino)
        #expect(try String(contentsOf: file, encoding: .utf8) == content)
    }

    @Test func preservesRowsAppendedDuringTrimBeforeRename() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("launches.jsonl")

        var content = ""
        for i in 0..<150 { content += Self.row(i, pad: 40) }
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        let trimmed = LaunchJournal.trim(file: file, maxBytes: 4_000, keepBytes: 2_000) {
            // Simulate another process appending through O_APPEND after the tail
            // copy completed and just before the atomic rename.
            Self.appendOAppend(Self.row(9001, event: "mcp.open"), to: file)
            Self.appendOAppend(Self.row(9002, event: "core.entry"), to: file)
        }
        #expect(trimmed)

        let rows = try Self.parseRows(in: file)
        let seqs = rows.compactMap { $0["seq"] as? Int }
        #expect(seqs.contains(149))
        #expect(seqs.contains(9001))
        #expect(seqs.contains(9002))
        #expect(seqs.suffix(2) == [9001, 9002])

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func concurrentOAppendProducesOnlyValidRows() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("launches.jsonl")

        var content = ""
        for i in 0..<400 { content += Self.row(i, pad: 120) }
        try Data(content.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        let started = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let writer = DispatchQueue(label: "yab.test.launch-journal-writer")
        writer.async {
            started.signal()
            for i in 10_000..<10_200 {
                Self.appendOAppend(Self.row(i, event: "concurrent.row"), to: file)
            }
            done.signal()
        }

        started.wait()
        let trimmed = LaunchJournal.trim(file: file, maxBytes: 16_000, keepBytes: 8_000)
        done.wait()
        #expect(trimmed)

        // Append one more row after trim settles to prove the live path works.
        Self.appendOAppend(Self.row(20_000, event: "after.trim"), to: file)

        let rows = try Self.parseRows(in: file)
        #expect(!rows.isEmpty)
        let seqs = rows.compactMap { $0["seq"] as? Int }
        #expect(seqs.count == rows.count)
        #expect(seqs.last == 20_000)
        // Old prefix was removed.
        #expect(!seqs.contains(0))

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        // No leftover trim temp files remain in the folder.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names == ["launches.jsonl"])
    }

    @Test func ignoresMissingFileAndSymlink() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missing = dir.appendingPathComponent("missing.jsonl")
        #expect(!LaunchJournal.trim(file: missing, maxBytes: 100, keepBytes: 50))
        #expect(!FileManager.default.fileExists(atPath: missing.path))

        let target = dir.appendingPathComponent("target.jsonl")
        let payload = String(repeating: Self.row(1, pad: 40), count: 20)
        try Data(payload.utf8).write(to: target)
        let link = dir.appendingPathComponent("launches.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        #expect(!LaunchJournal.trim(file: link, maxBytes: 100, keepBytes: 50))
        #expect(try String(contentsOf: target, encoding: .utf8) == payload)
    }
}
