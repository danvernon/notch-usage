import Foundation
import Testing

@testable import ClaudeUsageCore

private func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}

/// Mirrors the real Codex `token_count` event shape.
private func codexLine(
    at timestamp: String,
    primaryPercent: Double,
    primaryWindowMinutes: Int = 10_080,
    resetsAt: Int = 1_785_321_407,
    secondary: String = "null",
    plan: String = "prolite"
) -> String {
    """
    {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count",\
    "rate_limits":{"limit_id":"codex","primary":{"used_percent":\(primaryPercent),\
    "window_minutes":\(primaryWindowMinutes),"resets_at":\(resetsAt)},"secondary":\(secondary),\
    "credits":{"has_credits":false,"unlimited":false,"balance":"0"},"plan_type":"\(plan)"}}}
    """
}

@Suite("CodexUsageReader")
struct CodexUsageReaderTests {
    let now = iso("2026-07-23T09:45:00Z")

    @Test("reads OpenAI's official percentage and reset time")
    func parsesRateLimits() throws {
        let data = Data(codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: 75.0).utf8)
        let usage = try #require(CodexUsageReader.parse(tail: data, now: now))

        #expect(usage.provider == .openai)
        #expect(usage.planType == "prolite")
        #expect(usage.origin == .logged)
        #expect(usage.creditBalance == "0")

        let window = try #require(usage.windows.first)
        #expect(window.percent == 75)
        // 10080 minutes = 7 days, so it maps onto the weekly vocabulary.
        #expect(window.kind == "weekly_all")
        // resets_at here is unix epoch seconds, not an ISO string.
        #expect(window.resetsAt == Date(timeIntervalSince1970: 1_785_321_407))
    }

    /// Codex reports a percentage but no severity, so one is inferred — using
    /// the same thresholds as Anthropic's own classification, to keep colours
    /// consistent across providers.
    @Test("infers severity from percentage", arguments: [
        (12.0, Severity.normal),
        (75.0, Severity.warning),
        (95.0, Severity.critical),
    ])
    func infersSeverity(percent: Double, expected: Severity) throws {
        let data = Data(codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: percent).utf8)
        let usage = try #require(CodexUsageReader.parse(tail: data, now: now))
        #expect(usage.windows.first?.severity == expected)
    }

    @Test("a short window maps to the session bucket")
    func shortWindowIsSession() throws {
        let data = Data(
            codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: 30, primaryWindowMinutes: 300).utf8
        )
        let usage = try #require(CodexUsageReader.parse(tail: data, now: now))
        #expect(usage.windows.first?.kind == "session")
    }

    @Test("reads both primary and secondary windows")
    func bothWindows() throws {
        let secondary = """
            {"used_percent":40.0,"window_minutes":300,"resets_at":1785300000}
            """
        let data = Data(
            codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: 75, secondary: secondary).utf8
        )
        let usage = try #require(CodexUsageReader.parse(tail: data, now: now))

        #expect(usage.windows.count == 2)
        // Session first: the tightest constraint should read first.
        #expect(usage.orderedWindows.map(\.kind) == ["session", "weekly_all"])
    }

    /// Logs are append-only, so the newest report is the true one.
    @Test("takes the most recent report in the tail")
    func takesLatest() throws {
        let jsonl = [
            codexLine(at: "2026-07-23T08:00:00.000Z", primaryPercent: 10),
            codexLine(at: "2026-07-23T09:00:00.000Z", primaryPercent: 55),
            codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: 79),
        ].joined(separator: "\n")

        let usage = try #require(CodexUsageReader.parse(tail: Data(jsonl.utf8), now: now))
        #expect(usage.windows.first?.percent == 79)
        #expect(usage.fetchedAt == iso("2026-07-23T09:43:29Z").addingTimeInterval(0.460))
    }

    /// Reading a fixed-size tail can slice the first line in half; that partial
    /// line must be skipped rather than aborting the scan.
    @Test("skips a truncated leading line")
    func skipsTruncatedHead() throws {
        let jsonl = """
            imestamp":"2026-07-23T07:00:00.000Z","payload":{"rate_limits":{"primary":
            \(codexLine(at: "2026-07-23T09:43:29.460Z", primaryPercent: 79))
            """
        let usage = try #require(CodexUsageReader.parse(tail: Data(jsonl.utf8), now: now))
        #expect(usage.windows.first?.percent == 79)
    }

    @Test("returns nil when the tail holds no rate limits")
    func noRateLimits() {
        let jsonl = """
            {"timestamp":"2026-07-23T09:00:00.000Z","type":"message","payload":{"text":"hi"}}
            """
        #expect(CodexUsageReader.parse(tail: Data(jsonl.utf8), now: now) == nil)
    }
}

@Suite("CodexUsageReader.load — concurrent sessions")
struct CodexConcurrentSessionTests {
    let now = iso("2026-07-24T09:20:00Z")

    /// Writes a rollout file with a given mtime and content into a temp
    /// directory shaped like `~/.codex`.
    private func writeRollout(
        in root: URL, name: String, mtime: Date, line: String
    ) throws {
        let url = root.appendingPathComponent("\(name).jsonl")
        try line.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: mtime], ofItemAtPath: url.path
        )
    }

    /// Reproduces the real observation: two sessions modified minutes apart,
    /// one reporting the account near its cap, the other reporting a fresh,
    /// low-usage window. The app must not show the optimistic one.
    @Test("picks the more conservative reading among concurrent sessions")
    func picksConservativeReading() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeRollout(
            in: root, name: "rollout-capped", mtime: now.addingTimeInterval(-120),
            line: codexLine(at: "2026-07-24T09:12:01.000Z", primaryPercent: 100)
        )
        try writeRollout(
            in: root, name: "rollout-fresh", mtime: now.addingTimeInterval(-6),
            line: codexLine(
                at: "2026-07-24T09:14:05.000Z", primaryPercent: 0,
                resetsAt: 1_785_485_642
            )
        )

        let usage = try #require(CodexUsageReader.load(root: root, now: now))
        #expect(usage.windows.first?.percent == 100, "the newer file must not win just by being newer")
    }

    /// A capped session goes quiet, but its reading stays binding until the
    /// window actually resets — usage inside a window only goes up. File age
    /// must not retire it.
    @Test("an hours-quiet capped session still wins while its window is open")
    func quietCappedSessionStillBinds() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Window resets 2026-07-29 — days away; the session just went quiet.
        try writeRollout(
            in: root, name: "rollout-quiet-capped", mtime: now.addingTimeInterval(-3600),
            line: codexLine(at: "2026-07-24T08:00:00.000Z", primaryPercent: 100)
        )
        try writeRollout(
            in: root, name: "rollout-current", mtime: now.addingTimeInterval(-30),
            line: codexLine(
                at: "2026-07-24T09:19:30.000Z", primaryPercent: 20,
                resetsAt: 1_785_485_642
            )
        )

        let usage = try #require(CodexUsageReader.load(root: root, now: now))
        #expect(usage.windows.first?.percent == 100)
    }

    /// The counterpart: once a capped window's reset passes, its reading is
    /// retired and the fresh counter takes over.
    @Test("an expired window's reading is dropped")
    func expiredWindowIsDropped() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // resets_at 2026-07-23 — already behind the test clock.
        try writeRollout(
            in: root, name: "rollout-old-window", mtime: now.addingTimeInterval(-3600),
            line: codexLine(
                at: "2026-07-23T08:00:00.000Z", primaryPercent: 100,
                resetsAt: 1_784_800_000
            )
        )
        try writeRollout(
            in: root, name: "rollout-current", mtime: now.addingTimeInterval(-30),
            line: codexLine(
                at: "2026-07-24T09:19:30.000Z", primaryPercent: 20,
                resetsAt: 1_785_485_642
            )
        )

        let usage = try #require(CodexUsageReader.load(root: root, now: now))
        #expect(usage.windows.first?.percent == 20)
    }

    @Test("returns nil when every known window has expired")
    func nilWhenAllExpired() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeRollout(
            in: root, name: "rollout-ancient", mtime: now.addingTimeInterval(-7200),
            line: codexLine(
                at: "2026-07-24T07:00:00.000Z", primaryPercent: 50,
                resetsAt: 1_784_800_000
            )
        )

        #expect(CodexUsageReader.load(root: root, now: now) == nil)
    }
}

@Suite("ProviderUsage")
struct ProviderUsageTests {
    let now = iso("2026-07-23T09:45:00Z")

    private func usage(_ windows: [LimitWindow]) -> ProviderUsage {
        ProviderUsage(
            provider: .openai, windows: windows, planType: "prolite",
            fetchedAt: now, origin: .logged
        )
    }

    @Test("headline window is the tightest live constraint")
    func headline() throws {
        let subject = usage([
            LimitWindow(kind: "session", group: "session", percent: 20, severity: .normal,
                        resetsAt: now.addingTimeInterval(3600), isActive: true),
            LimitWindow(kind: "weekly_all", group: "weekly", percent: 79, severity: .warning,
                        resetsAt: now.addingTimeInterval(86_400), isActive: false),
        ])
        #expect(subject.headlineWindow(now: now)?.kind == "weekly_all")
    }

    @Test("an expired window is not chosen as the headline")
    func headlineIgnoresExpired() throws {
        let subject = usage([
            LimitWindow(kind: "session", group: "session", percent: 20, severity: .normal,
                        resetsAt: now.addingTimeInterval(3600), isActive: true),
            LimitWindow(kind: "weekly_all", group: "weekly", percent: 99, severity: .critical,
                        resetsAt: now.addingTimeInterval(-3600), isActive: false),
        ])
        #expect(subject.headlineWindow(now: now)?.kind == "session")
    }
}
