import Foundation
import Testing

@testable import ClaudeUsageCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
    )
    return try Data(contentsOf: url)
}

private func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}

/// Captured from a real 200 response, so these lock in the live wire format.
@Suite("Live usage endpoint")
struct LiveUsageTests {
    let decoder = UsageDecoder()
    let fetchedAt = iso("2026-07-23T09:00:00Z")

    @Test("decodes the live payload, which has no wrapper or timestamp")
    func decodesLive() throws {
        let snapshot = try decoder.decodeLive(fixture("live-usage"), fetchedAt: fetchedAt)

        #expect(snapshot.windows.count == 2)
        #expect(snapshot.fetchedAt == fetchedAt, "live data is stamped with observation time")
        #expect(snapshot.accountUUID == nil, "live response carries no account id")

        let session = try #require(snapshot.sessionWindow)
        #expect(session.percent == 19)
        #expect(session.severity == .normal)

        #expect(snapshot.weeklyWindow?.percent == 20)
    }

    /// The live endpoint reports `utilization: 19.0` and `used_credits: 0.0`
    /// where the cached config uses integers. A strict `Int` decode threw here,
    /// failing the whole response over a cosmetic difference.
    @Test("tolerates float-encoded numbers from the live endpoint")
    func tolerantOfFloats() throws {
        let extra = try #require(
            try decoder.decodeLive(fixture("live-usage"), fetchedAt: fetchedAt).extraUsage
        )
        #expect(extra.usedCredits == 0)
        #expect(extra.percent == 0)
        #expect(extra.monthlyLimit == 4000)
        #expect(extra.currency == "GBP")
    }

    @Test("live data is always fresh by construction")
    func liveIsFresh() throws {
        let snapshot = try decoder.decodeLive(fixture("live-usage"), fetchedAt: fetchedAt)
        #expect(snapshot.age(now: fetchedAt.addingTimeInterval(5)) == .fresh)
    }

    @Test("a live window still expires once its reset time passes")
    func liveWindowsStillExpire() throws {
        let snapshot = try decoder.decodeLive(fixture("live-usage"), fetchedAt: fetchedAt)
        let session = try #require(snapshot.sessionWindow)

        // Payload resets at 12:49:59Z.
        #expect(session.hasExpired(now: iso("2026-07-23T12:00:00Z")) == false)
        #expect(session.hasExpired(now: iso("2026-07-23T13:00:00Z")))
    }

    @Test("garbage from the endpoint is reported as malformed")
    func rejectsGarbage() {
        #expect(throws: UsageDecodingError.malformedJSON) {
            try decoder.decodeLive(Data("<html>502</html>".utf8), fetchedAt: fetchedAt)
        }
    }
}

@Suite("LenientInt")
struct LenientIntTests {
    private struct Box: Decodable { let n: LenientInt }

    @Test("accepts both integer and float encodings", arguments: [
        ("{\"n\": 93}", 93),
        ("{\"n\": 19.0}", 19),
        ("{\"n\": 19.6}", 20),
        ("{\"n\": 0.0}", 0),
    ])
    func acceptsBoth(json: String, expected: Int) throws {
        let box = try JSONDecoder().decode(Box.self, from: Data(json.utf8))
        #expect(box.n.value == expected)
    }

    @Test("rejects non-numbers rather than defaulting to zero")
    func rejectsStrings() {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(Box.self, from: Data("{\"n\": \"nope\"}".utf8))
        }
    }
}

@Suite("Credential parsing")
struct CredentialParsingTests {
    /// Structure only — no real token material.
    private let sample = Data("""
        {
          "claudeAiOauth": {
            "accessToken": "fake-token",
            "refreshToken": "fake-refresh",
            "expiresAt": 1784808841574,
            "subscriptionType": "pro"
          }
        }
        """.utf8)

    @Test("extracts the Claude subscription token, ignoring MCP entries")
    func parses() throws {
        let credentials = try ClaudeCredentials.parse(sample)
        #expect(credentials.accessToken == "fake-token")
        #expect(credentials.subscriptionType == "pro")
    }

    @Test("knows when a token has expired")
    func expiry() throws {
        let credentials = try ClaudeCredentials.parse(sample)
        // Token expires 2026-07-23T12:14:01Z.
        #expect(credentials.isExpired(now: iso("2026-07-23T09:00:00Z")) == false)
        #expect(credentials.isExpired(now: iso("2026-07-24T09:00:00Z")))
    }

    @Test("rejects a payload with no Claude OAuth section")
    func rejectsMcpOnly() {
        let mcpOnly = Data("{\"mcpOAuth\":{\"some-server\":{\"accessToken\":\"x\"}}}".utf8)
        #expect(throws: CredentialsError.malformed) {
            try ClaudeCredentials.parse(mcpOnly)
        }
    }
}
