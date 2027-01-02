import Foundation
import Darwin

/// Local launch provenance, including orderly exits which have no crash report.
/// No URLs, page content, command arguments, or environment values are recorded.
public enum LaunchJournal {
    /// Trim once the log passes 1 MiB, keeping the newest 512 KiB.
    /// Matches LoadFailureLog's 1 MiB cap and Watchdog's 2:1 keep-half rule.
    public static let maxBytes = 1_048_576
    public static let keepBytes = 524_288

    private static let trimQueue = DispatchQueue(label: "yab.launch-journal-trim", qos: .utility)

    public static var file: URL {
        Store.folder.appendingPathComponent("launches.jsonl")
    }

    public static func record(_ event: String, target: URL? = nil, child: pid_t? = nil) {
        guard !Store.unitTests else { return }
        var fields: [String: Any] = ["event": event, "time": Date().timeIntervalSince1970,
            "pid": getpid(), "ppid": getppid(), "testing": Store.testing, "bundle": Bundle.main.bundlePath,
            "executable": Bundle.main.executablePath ?? "", "argv0": CommandLine.arguments.first ?? ""]
        if let target { fields["target"] = target.path }
        if let child { fields["child"] = child }
        guard var data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        data.append(10)
        // One O_APPEND write also permits an app and its helper to record
        // concurrently without either replacing the other's launch history.
        let folder = Store.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("launches.jsonl").path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        data.withUnsafeBytes { bytes in _ = write(fd, bytes.baseAddress, bytes.count) }
    }

    /// Shrinks an oversized launch log off the main thread. Called once per
    /// browser launch after OneYab acquires the profile lock.
    public static func trimInBackground() {
        guard !Store.unitTests else { return }
        let target = file
        trimQueue.async {
            trim(file: target)
        }
    }

    /// Keeps only the newest `keepBytes` of `file`, cut at a line boundary,
    /// when its size exceeds `maxBytes`. Streams from the tail in fixed chunks
    /// so an 800 MB file is never loaded into memory, then replaces the file
    /// atomically with rename rather than truncating in place: in-place
    /// truncation could corrupt concurrent O_APPEND writes or wipe the log on
    /// crash. Any rows appended to the old inode during the copy are drained
    /// onto the new inode after rename; only a writer whose open happened
    /// before rename and whose write completes after the post-rename drain
    /// could lose its row into the unlinked inode.
    @discardableResult
    public static func trim(file: URL, maxBytes: Int = LaunchJournal.maxBytes,
                            keepBytes: Int = LaunchJournal.keepBytes,
                            beforeRename: () -> Void = {}) -> Bool {
        guard maxBytes > 0, keepBytes > 0, keepBytes <= maxBytes else { return false }
        let srcFd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard srcFd >= 0 else { return false }
        defer { close(srcFd) }
        var st = stat()
        guard fstat(srcFd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        let size = Int64(st.st_size)
        guard size > Int64(maxBytes) else { return false }

        let targetStart = max(Int64(0), size - Int64(keepBytes))
        // Step back one byte when not at byte 0: if that byte is already '\n',
        // targetStart itself begins a complete line.
        var offset: Int64 = targetStart > 0 ? targetStart - 1 : 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)

        let tmpURL = file.deletingLastPathComponent()
            .appendingPathComponent(".launches.jsonl.trim-\(getpid())-\(UUID().uuidString)")
        let tmpFd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o600)
        guard tmpFd >= 0 else { return false }
        var renamed = false
        defer {
            close(tmpFd)
            if !renamed { unlink(tmpURL.path) }
        }
        guard fchmod(tmpFd, 0o600) == 0 else { return false }

        var needBoundary = targetStart > 0
        while true {
            let n = preadChunk(srcFd, &buffer, at: offset)
            guard n >= 0 else { return false }
            if n == 0 { break }
            offset += Int64(n)
            var start = 0
            if needBoundary {
                guard let newline = buffer[0..<n].firstIndex(of: 10) else { continue }
                needBoundary = false
                start = newline + 1
            }
            if start < n {
                let ok = buffer.withUnsafeBytes { ptr in
                    writeAll(tmpFd, ptr.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: start), n - start)
                }
                guard ok else { return false }
            }
        }

        beforeRename()

        // If another process already replaced the file, back off instead of
        // overwriting its copy.
        var current = stat()
        guard lstat(file.path, &current) == 0,
              current.st_ino == st.st_ino, current.st_dev == st.st_dev else { return false }
        guard Darwin.rename(tmpURL.path, file.path) == 0 else { return false }
        renamed = true

        // Copy any rows appended to the old inode while we copied the tail or
        // just before rename. tmpFd uses O_APPEND, so these writes cannot
        // overwrite rows already appended to the new inode after rename.
        while true {
            let n = preadChunk(srcFd, &buffer, at: offset)
            if n <= 0 { break }
            var count = n
            if n == buffer.count, buffer[n - 1] != 10, let lastNewline = buffer[0..<n].lastIndex(of: 10) {
                count = lastNewline + 1
            }
            offset += Int64(count)
            let ok = buffer.withUnsafeBytes { ptr in
                writeAll(tmpFd, ptr.baseAddress!.assumingMemoryBound(to: UInt8.self), count)
            }
            if !ok { break }
        }
        return true
    }

    private static func preadChunk(_ fd: Int32, _ buffer: inout [UInt8], at offset: Int64) -> Int {
        let capacity = buffer.count
        while true {
            let n = buffer.withUnsafeMutableBytes { ptr in
                Darwin.pread(fd, ptr.baseAddress, capacity, off_t(offset))
            }
            if n < 0 && errno == EINTR { continue }
            return n
        }
    }

    private static func writeAll(_ fd: Int32, _ base: UnsafePointer<UInt8>, _ count: Int) -> Bool {
        var written = 0
        while written < count {
            let n = Darwin.write(fd, base.advanced(by: written), count - written)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            written += n
        }
        return true
    }
}
