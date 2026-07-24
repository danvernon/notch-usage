import Foundation

/// Fetches live usage from the same endpoint Claude Code uses.
///
/// **This is an undocumented, private endpoint.** It is not part of Anthropic's
/// public API, carries no compatibility guarantee, and may change or stop
/// working without notice. Every failure path therefore falls back to the
/// cached figures rather than breaking the app.
public struct UsageAPIClient: Sendable {
    public enum APIError: Error, Equatable {
        /// Token rejected. Running Claude Code refreshes it in place.
        case unauthorized
        case http(Int)
        case transport(String)
    }

    /// Verified against a live Pro account; returns the same object that
    /// appears nested under `cachedUsageUtilization.utilization` in the config.
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    /// The beta header Claude Code sends for OAuth-authenticated requests.
    /// Without it the endpoint rejects the token.
    public static let betaHeader = "oauth-2025-04-20"

    private let session: URLSession
    private let decoder = UsageDecoder()

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(credentials: ClaudeCredentials, now: Date = .now) async throws -> UsageSnapshot {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue("notch-usage", forHTTPHeaderField: "User-Agent")
        // Short: this runs on a repeating timer, so a hung request must not
        // pile up behind the next one.
        request.timeoutInterval = 15

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.transport("no HTTP response")
        }

        switch http.statusCode {
        case 200:
            // `fetchedAt` is the observation time — the live payload, unlike
            // the cache, carries no timestamp of its own.
            return try decoder.decodeLive(data, fetchedAt: now)
        case 401, 403:
            throw APIError.unauthorized
        default:
            throw APIError.http(http.statusCode)
        }
    }
}
