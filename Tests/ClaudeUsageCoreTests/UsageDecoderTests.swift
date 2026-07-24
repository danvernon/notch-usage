import Foundation
import Testing

@testable import ClaudeUsageCore

// MARK: - Helpers

private func fixture(_ name: String) throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
        "missing fixture \(name).json"
    )
    return try Data(contentsOf: url)
}

private func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}

/// The moment the Pro fixture was captured, per its `fetchedAtMs`.
private let capturedAt = Date(timeIntervalSince1970: 1_784_566_916.328)
/// A time while the fixture's 5-hour window is still open.
private let duringWindow = iso("2026-07-20T18:00:00Z")
/// Two days later — both fixture windows have long since reset.
private let longAfter = iso("2026-07-22T22:00:00Z")

// MARK: - Decoding

@Suite("UsageDecoder")
struct UsageDecoderTests {
    let decoder = UsageDecoder()

    @Test("decodes the generic limits array from a Pro payload")
    func decodesProLimits() throws {
        let snapshot = try decoder.decode(fixture("pro"))

        #expect(snapshot.windows.count == 2)
        #expect(snapshot.accountUUID == "00000000-0000-0000-0000-000000000000")
        #expect(abs(snapshot.fetchedAt.timeIntervalSince(capturedAt)) < 0.01)

        let session = try #require(snapshot.sessionWindow)
        #expect(session.percent == 93)
        #expect(session.severity == .critical)
        #expect(session.isActive)
        #expect(session.shortLabel == "5h")

        let weekly = try #require(snapshot.weeklyWindow)
        #expect(weekly.percent == 62)
        #expect(weekly.severity == .normal)
        #expect(weekly.shortLabel == "7d")
    }

    @Test("hides extra usage that the account has not enabled")
    func extraUsageDisabled() throws {
        let extra = try #require(try decoder.decode(fixture("pro")).extraUsage)
        #expect(extra.isEnabled == false)
        #expect(extra.disabledReason == "out_of_credits")
    }

    @Test("decodes plan-specific windows and unknown server-side kinds")
    func decodesMaxPayload() throws {
        let snapshot = try decoder.decode(fixture("max"))

        #expect(snapshot.windows.count == 4)
        #expect(snapshot.window(kind: "weekly_opus")?.percent == 88)
        #expect(snapshot.window(kind: "weekly_opus")?.shortLabel == "7d Opus")

        // A limit kind this build has never heard of must still surface,
        // humanised, rather than being silently dropped.
        let unknown = try #require(snapshot.window(kind: "atlas_pergola"))
        #expect(unknown.shortLabel == "atlas pergola")
    }

    @Test("an unrecognised severity degrades to normal instead of failing")
    func unknownSeverityIsLenient() throws {
        let snapshot = try decoder.decode(fixture("max"))
        #expect(snapshot.window(kind: "atlas_pergola")?.severity == .normal)
    }

    @Test("converts extra-usage minor units using the payload's decimal places")
    func extraUsageMajorUnits() throws {
        let extra = try #require(try decoder.decode(fixture("max")).extraUsage)
        #expect(extra.isEnabled)
        #expect(extra.limitMajorUnits == 40.0)
        #expect(extra.usedMajorUnits == 12.5)
        #expect(extra.currency == "GBP")
    }

    @Test("falls back to legacy named buckets when limits[] is empty")
    func legacyFallback() throws {
        let snapshot = try decoder.decode(fixture("legacy-only"))

        #expect(snapshot.windows.count == 2)
        #expect(snapshot.sessionWindow?.percent == 71)
        #expect(snapshot.weeklyWindow?.percent == 40)
        // Legacy payloads carry no severity, so it is inferred.
        #expect(snapshot.sessionWindow?.severity == .warning)
        #expect(snapshot.weeklyWindow?.severity == .normal)
    }

    @Test("reports a missing usage cache distinctly from a broken file")
    func missingUsageCache() throws {
        let data = try fixture("no-usage-cache")
        #expect(throws: UsageDecodingError.noUsageCache) {
            try decoder.decode(data)
        }
    }

    @Test("reports a mid-write truncated file as malformed")
    func truncatedFile() throws {
        let data = try fixture("truncated")
        #expect(throws: UsageDecodingError.malformedJSON) {
            try decoder.decode(data)
        }
    }
}

// MARK: - Timestamps

@Suite("ISO8601Lenient")
struct ISO8601LenientTests {
    @Test("parses Anthropic's 6-digit fractional seconds")
    func parsesSixDigitFraction() throws {
        let date = try #require(ISO8601Lenient.date(from: "2026-07-20T19:50:00.250509+00:00"))
        #expect(abs(date.timeIntervalSince(iso("2026-07-20T19:50:00Z")) - 0.250) < 0.001)
    }

    @Test("parses timestamps with no fractional part")
    func parsesWithoutFraction() throws {
        let date = try #require(ISO8601Lenient.date(from: "2026-07-20T19:50:00Z"))
        #expect(date == iso("2026-07-20T19:50:00Z"))
    }

    @Test("truncation keeps three digits and preserves the timezone suffix")
    func truncation() {
        #expect(
            ISO8601Lenient.truncateFractionalSeconds("2026-07-20T19:50:00.250509+00:00")
                == "2026-07-20T19:50:00.250+00:00"
        )
        // Already short enough — nothing to do.
        #expect(ISO8601Lenient.truncateFractionalSeconds("2026-07-20T19:50:00.250Z") == nil)
    }

    @Test("garbage returns nil rather than a wrong date")
    func rejectsGarbage() {
        #expect(ISO8601Lenient.date(from: "not a date") == nil)
    }
}
