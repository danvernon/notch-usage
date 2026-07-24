import Foundation
import Testing

@testable import ClaudeUsageCore

private func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}

private let capturedAt = Date(timeIntervalSince1970: 1_784_566_916.328)
private let duringWindow = iso("2026-07-20T18:00:00Z")
private let longAfter = iso("2026-07-22T22:00:00Z")

private func fixture(_ name: String) throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
    )
    return try Data(contentsOf: url)
}

@Suite("Window expiry")
struct WindowExpiryTests {
    @Test("a window is live before its reset time")
    func liveBeforeReset() throws {
        let session = try #require(UsageDecoder().decode(fixture("pro")).sessionWindow)

        #expect(session.hasExpired(now: duringWindow) == false)
        #expect(session.displaySeverity(now: duringWindow) == .critical)
        #expect(ResetCountdown.format(session.timeUntilReset(now: duringWindow)!) == "1h50m")
    }

    /// The regression this app exists to avoid: a cached 93% `critical` from a
    /// window that reset two days ago must not be painted red as if it were
    /// current.
    @Test("an expired window stops reporting critical severity")
    func expiredWindowIsNotCritical() throws {
        let session = try #require(UsageDecoder().decode(fixture("pro")).sessionWindow)

        #expect(session.hasExpired(now: longAfter))
        #expect(session.severity == .critical, "raw payload value is preserved")
        #expect(session.displaySeverity(now: longAfter) == .normal, "but display is suppressed")
        #expect(session.timeUntilReset(now: longAfter) == nil)
    }

    /// The UI shows how much allowance is left, not how much was used.
    @Test("remaining is the inverse of used while the window is live")
    func remainingInvertsUsed() throws {
        let session = try #require(UsageDecoder().decode(fixture("pro")).sessionWindow)
        #expect(session.percent == 93, "stored value stays as reported: used")
        #expect(session.remainingPercent(now: duringWindow) == 7, "but display shows what's left")
    }

    /// The 429 incident: a rate-limited live path fell back to a stale cache
    /// whose windows had expired, and "reset means 100% left" presented a full
    /// allowance to a user who was actually capped. Expired now means unknown.
    @Test("a reset window declines to report a figure")
    func remainingAfterResetIsUnknown() throws {
        let session = try #require(UsageDecoder().decode(fixture("pro")).sessionWindow)
        #expect(session.remainingPercent(now: longAfter) == nil)
    }

    @Test("remaining never goes negative if the server reports over 100")
    func remainingClampsAtZero() {
        let over = LimitWindow(
            kind: "session", group: "session", percent: 130,
            severity: .critical, resetsAt: longAfter.addingTimeInterval(3600), isActive: true
        )
        #expect(over.remainingPercent(now: duringWindow) == 0)
    }

    @Test("a window with no reset time never counts as expired")
    func missingResetNeverExpires() {
        let window = LimitWindow(
            kind: "session", group: "session", percent: 50,
            severity: .warning, resetsAt: nil, isActive: true
        )
        #expect(window.hasExpired(now: longAfter) == false)
        #expect(window.displaySeverity(now: longAfter) == .warning)
    }
}

@Suite("DataAge")
struct DataAgeTests {
    @Test("recent data is fresh")
    func fresh() {
        #expect(DataAge(fetchedAt: capturedAt, now: capturedAt.addingTimeInterval(60)) == .fresh)
    }

    @Test("data from earlier in the session is aging, not stale")
    func aging() {
        let age = DataAge(fetchedAt: capturedAt, now: capturedAt.addingTimeInterval(600))
        #expect(age == .aging(600))
        #expect(age.needsStalenessWarning == false)
    }

    @Test("data from a previous day is stale and must be flagged")
    func stale() {
        let age = DataAge(fetchedAt: capturedAt, now: longAfter)
        #expect(age.needsStalenessWarning)
        #expect(RelativeAge.describe(age.seconds) == "2d ago")
    }

    /// Clock skew, or a config written by a machine slightly ahead, must not
    /// produce a negative age and a nonsensical "in 3 minutes" label.
    @Test("a future timestamp is treated as fresh, not negative")
    func futureTimestamp() {
        let age = DataAge(fetchedAt: capturedAt, now: capturedAt.addingTimeInterval(-300))
        #expect(age == .fresh)
        #expect(age.seconds == 0)
    }
}

@Suite("Formatting")
struct FormattingTests {
    @Test("matches the reference two-unit style", arguments: [
        (4 * 3600 + 11 * 60, "4h11m"),
        (6 * 86400 + 12 * 3600, "6d12h"),
        (11 * 60, "11m"),
        (30, "<1m"),
        (3600, "1h0m"),
    ])
    func countdown(seconds: Int, expected: String) {
        #expect(ResetCountdown.format(TimeInterval(seconds)) == expected)
    }

    @Test("an elapsed interval has no countdown")
    func elapsedCountdown() {
        #expect(ResetCountdown.format(0) == nil)
        #expect(ResetCountdown.format(-60) == nil)
    }

    @Test("relative age rounds to a single unit", arguments: [
        (30.0, "just now"),
        (300.0, "5m ago"),
        (7200.0, "2h ago"),
        (172_800.0, "2d ago"),
    ])
    func relativeAge(seconds: Double, expected: String) {
        #expect(RelativeAge.describe(seconds) == expected)
    }
}

@Suite("Snapshot ordering")
struct SnapshotOrderingTests {
    @Test("pins the two headline windows first")
    func ordering() throws {
        let snapshot = try UsageDecoder().decode(fixture("max"))
        #expect(snapshot.orderedWindows.map(\.kind)
            == ["session", "weekly_all", "atlas_pergola", "weekly_opus"])
    }

    @Test("the most constrained window ignores ones that already reset")
    func mostConstrained() throws {
        let snapshot = try UsageDecoder().decode(fixture("max"))

        // Before any reset, the 88% Opus window is the binding constraint.
        #expect(snapshot.mostConstrainedWindow(now: duringWindow)?.kind == "weekly_opus")
        // After every window has reset, nothing is constraining.
        #expect(snapshot.mostConstrainedWindow(now: iso("2026-07-25T00:00:00Z")) == nil)
    }
}
