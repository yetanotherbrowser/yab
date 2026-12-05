import Foundation
import Testing
import YabStore
@testable import Fast

@MainActor
@Suite(.serialized)
struct WarmClaudeWriteTests {
    private func makeSlowClaude(sleepSeconds: String, reply: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-claude-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("slow-claude")
        let tail = reply.map { "IFS= read -r _line\nprintf '%s\\n' '\($0)'\n" } ?? "sleep 2\n"
        let body = "#!/bin/sh\nsleep \(sleepSeconds)\n\(tail)"
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    @Test func sendingToSlowReaderDoesNotBlockMainThread() async throws {
        let script = try makeSlowClaude(sleepSeconds: "0.7", reply: #"{"type":"result","result":"ok"}"#)
        let dir = script.deletingLastPathComponent()
        let room = "agent/test-warm-write-" + UUID().uuidString
        let roomURL = Store.file(room)
        let previousEnv = ProcessInfo.processInfo.environment["YAB_AGENT_CLAUDE"]
        let previousCached = Shell.cached
        let previousLevel = AIUse.level()
        let hadConsent = ProviderConsent.shared.allows("claude")

        setenv("YAB_AGENT_CLAUDE", script.path, 1)
        Shell.cached = nil
        AIUse.set(.on)
        if !hadConsent { ProviderConsent.shared.grant("claude") }

        let warm = WarmClaude(room: room, idle: 30, background: true) { [] }
        defer {
            warm.stop()
            if !hadConsent { ProviderConsent.shared.revoke("claude") }
            AIUse.set(previousLevel)
            Shell.cached = previousCached
            if let previousEnv { setenv("YAB_AGENT_CLAUDE", previousEnv, 1) }
            else { unsetenv("YAB_AGENT_CLAUDE") }
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        // Resolve launch environment before measuring so login-shell discovery
        // does not skew main-thread latency or timeout windows.
        _ = await AgentLaunch.environment()
        let probe = MainLagProbe()
        probe.start()
        let admission = try #require(AIUse.backgroundPermit())
        // 128 KiB exceeds the macOS kernel pipe buffer, so a synchronous write
        // on the main thread blocks until slow-claude wakes and reads stdin.
        let payload = String(repeating: "x", count: 131_072)
        let answer = await warm.ask(payload, within: 5, admission: admission)
        let maxLag = probe.stop()

        #expect(answer == "ok")
        #expect(maxLag < 0.35, "Main thread stalled for \(maxLag)s while writing to WarmClaude stdin")
    }

    @Test func revokingAIWhilePipeIsBlockedDoesNotDeadlockOrStallMainThread() async throws {
        let script = try makeSlowClaude(sleepSeconds: "1.2", reply: nil)
        let dir = script.deletingLastPathComponent()
        let room = "agent/test-warm-revoke-" + UUID().uuidString
        let roomURL = Store.file(room)
        let previousEnv = ProcessInfo.processInfo.environment["YAB_AGENT_CLAUDE"]
        let previousCached = Shell.cached
        let previousLevel = AIUse.level()
        let hadConsent = ProviderConsent.shared.allows("claude")

        setenv("YAB_AGENT_CLAUDE", script.path, 1)
        Shell.cached = nil
        AIUse.set(.on)
        if !hadConsent { ProviderConsent.shared.grant("claude") }

        let warm = WarmClaude(room: room, idle: 30, background: true) { [] }
        defer {
            warm.stop()
            if !hadConsent { ProviderConsent.shared.revoke("claude") }
            AIUse.set(previousLevel)
            Shell.cached = previousCached
            if let previousEnv { setenv("YAB_AGENT_CLAUDE", previousEnv, 1) }
            else { unsetenv("YAB_AGENT_CLAUDE") }
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: roomURL)
        }

        _ = await AgentLaunch.environment()
        let admission = try #require(AIUse.backgroundPermit())
        let payload = String(repeating: "y", count: 131_072)
        let askTask = Task { @MainActor in
            await warm.ask(payload, within: 5, admission: admission)
        }

        // Wait until the helper process has spawned and the write is in flight.
        let deadline = Date().addingTimeInterval(5)
        while !warm.running, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(warm.running)
        try await Task.sleep(nanoseconds: 50_000_000)

        let before = ProcessInfo.processInfo.systemUptime
        AIUse.set(.off)
        warm.stop()
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        _ = await askTask.value

        #expect(elapsed < 0.35, "Changing AIUse while pipe write was blocked stalled main thread for \(elapsed)s")
    }
}

private final class MainLagProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var maxLag: TimeInterval = 0
    private let queue = DispatchQueue(label: "yab.test.main-lag-probe", qos: .userInteractive)

    func start() {
        lock.withLock { running = true; maxLag = 0 }
        queue.async { [weak self] in
            while let self, self.lock.withLock({ self.running }) {
                let sent = ProcessInfo.processInfo.systemUptime
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.main.async {
                    let lag = ProcessInfo.processInfo.systemUptime - sent
                    self.lock.withLock { if lag > self.maxLag { self.maxLag = lag } }
                    group.leave()
                }
                _ = group.wait(timeout: .now() + 2)
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    func stop() -> TimeInterval {
        lock.withLock {
            running = false
            return maxLag
        }
    }
}
