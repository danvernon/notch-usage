import Foundation

public enum UsageDecodingError: Error, Equatable {
    /// The file is not valid JSON. Expected transiently: Claude Code rewrites
    /// this ~171KB file frequently, so a read can land mid-write.
    case malformedJSON
    /// Valid config, but Claude Code has never populated the usage cache.
    case noUsageCache
}

/// Turns raw usage JSON into a `UsageSnapshot`.
///
/// Handles two wire formats that share an inner shape:
///
/// - the **cached** form in `~/.claude.json`, wrapped in
///   `cachedUsageUtilization` with a `fetchedAtMs` and `accountUuid`;
/// - the **live** form returned by the usage endpoint, which is that inner
///   object on its own.
///
/// They are not byte-identical: the live response reports `utilization` and
/// `used_credits` as floats (`19.0`) where the cache uses integers (`93`), so
/// every number here is decoded leniently. A strict `Int` would have thrown on
/// live data.
///
/// Pure by design: takes `Data`, never a path or a URL.
public struct UsageDecoder: Sendable {
    public init() {}

    /// Decodes the `cachedUsageUtilization` block from `~/.claude.json`.
    public func decode(_ data: Data) throws -> UsageSnapshot {
        let config: RawConfig
        do {
            config = try Self.jsonDecoder.decode(RawConfig.self, from: data)
        } catch {
            throw UsageDecodingError.malformedJSON
        }

        guard let cache = config.cachedUsageUtilization else {
            throw UsageDecodingError.noUsageCache
        }

        return Self.makeSnapshot(
            from: cache.utilization,
            fetchedAt: Date(timeIntervalSince1970: cache.fetchedAtMs / 1000),
            accountUUID: cache.accountUuid
        )
    }

    /// Decodes a live usage response, which has no embedded timestamp — the
    /// caller supplies the fetch time it observed.
    public func decodeLive(_ data: Data, fetchedAt: Date) throws -> UsageSnapshot {
        let raw: RawUtilization
        do {
            raw = try Self.jsonDecoder.decode(RawUtilization.self, from: data)
        } catch {
            throw UsageDecodingError.malformedJSON
        }
        return Self.makeSnapshot(from: raw, fetchedAt: fetchedAt, accountUUID: nil)
    }

    private static var jsonDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    // MARK: - Shared assembly

    private static func makeSnapshot(
        from utilization: RawUtilization?,
        fetchedAt: Date,
        accountUUID: String?
    ) -> UsageSnapshot {
        // Prefer the generic `limits` array; it is the forward-compatible shape
        // and already carries server-assigned severity. Fall back to the legacy
        // named buckets only when it is absent or empty.
        var windows = (utilization?.limits ?? []).map { raw in
            LimitWindow(
                kind: raw.kind,
                group: raw.group,
                percent: raw.percent.value,
                severity: Severity(lenient: raw.severity),
                resetsAt: raw.resetsAt.flatMap(ISO8601Lenient.date(from:)),
                isActive: raw.isActive ?? false
            )
        }

        if windows.isEmpty, let utilization {
            windows = legacyWindows(from: utilization)
        }

        return UsageSnapshot(
            fetchedAt: fetchedAt,
            accountUUID: accountUUID,
            windows: windows,
            extraUsage: utilization?.extraUsage.map { raw in
                ExtraUsage(
                    isEnabled: raw.isEnabled ?? false,
                    monthlyLimit: raw.monthlyLimit?.value ?? 0,
                    usedCredits: raw.usedCredits?.value ?? 0,
                    percent: raw.utilization?.value ?? 0,
                    currency: raw.currency ?? "USD",
                    decimalPlaces: raw.decimalPlaces?.value ?? 2,
                    disabledReason: raw.disabledReason
                )
            }
        )
    }

    /// Synthesises windows from the older named buckets. Severity is inferred
    /// here because the legacy shape does not carry it.
    private static func legacyWindows(from raw: RawUtilization) -> [LimitWindow] {
        let mapping: [(String, String, RawLegacyWindow?)] = [
            ("session", "session", raw.fiveHour),
            ("weekly_all", "weekly", raw.sevenDay),
            ("weekly_opus", "weekly", raw.sevenDayOpus),
            ("weekly_sonnet", "weekly", raw.sevenDaySonnet),
        ]

        return mapping.compactMap { kind, group, bucket in
            guard let bucket, let percent = bucket.utilization?.value else { return nil }
            return LimitWindow(
                kind: kind,
                group: group,
                percent: percent,
                severity: inferSeverity(percent: percent),
                resetsAt: bucket.resetsAt.flatMap(ISO8601Lenient.date(from:)),
                isActive: false
            )
        }
    }

    /// Only used for the legacy path. Thresholds chosen to match the observed
    /// server behaviour (93% reported as `critical`).
    private static func inferSeverity(percent: Int) -> Severity {
        switch percent {
        case ..<70: return .normal
        case ..<90: return .warning
        default: return .critical
        }
    }
}

// MARK: - Lenient numbers

/// Decodes an integer that the server may send as either `93` or `19.0`.
///
/// The cached and live payloads disagree on this, and a plain `Int` throws on
/// the float form — which would have failed the entire decode of a live
/// response over a cosmetic difference.
struct LenientInt: Decodable, Equatable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = Int(double.rounded())
        } else {
            throw DecodingError.typeMismatch(
                Int.self,
                .init(codingPath: decoder.codingPath, debugDescription: "not a number")
            )
        }
    }
}

// MARK: - Lenient ISO8601

/// Parses Anthropic's timestamps, which carry 6-digit fractional seconds
/// (`2026-07-20T19:50:00.250509+00:00`).
///
/// `ISO8601DateFormatter` is documented around 3-digit fractions, so we retry
/// with the fraction truncated rather than trusting one code path. A date that
/// silently fails to parse would disable expiry detection — the exact bug that
/// makes the app display stale numbers as current.
enum ISO8601Lenient {
    static func date(from raw: String) -> Date? {
        // Formatters are created per call rather than cached: decoding happens
        // only when data changes, and this avoids sharing non-Sendable
        // formatter state across concurrency domains.
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) { return date }

        guard let truncated = truncateFractionalSeconds(raw) else { return nil }
        return fractional.date(from: truncated) ?? plain.date(from: truncated)
    }

    /// Clamps `.250509` to `.250`, leaving the timezone suffix intact.
    static func truncateFractionalSeconds(_ raw: String) -> String? {
        guard let dot = raw.firstIndex(of: ".") else { return nil }

        let afterDot = raw.index(after: dot)
        var end = afterDot
        while end < raw.endIndex, raw[end].isNumber {
            end = raw.index(after: end)
        }

        let digitCount = raw.distance(from: afterDot, to: end)
        guard digitCount > 3 else { return nil }

        let keepEnd = raw.index(afterDot, offsetBy: 3)
        return String(raw[raw.startIndex..<keepEnd]) + String(raw[end...])
    }
}

// MARK: - Raw wire types

private struct RawConfig: Decodable {
    let cachedUsageUtilization: RawCache?
}

private struct RawCache: Decodable {
    let fetchedAtMs: Double
    let accountUuid: String?
    let utilization: RawUtilization?
}

private struct RawUtilization: Decodable {
    let limits: [RawLimit]?
    let fiveHour: RawLegacyWindow?
    let sevenDay: RawLegacyWindow?
    let sevenDayOpus: RawLegacyWindow?
    let sevenDaySonnet: RawLegacyWindow?
    let extraUsage: RawExtraUsage?
}

private struct RawLimit: Decodable {
    let kind: String
    let group: String
    let percent: LenientInt
    let severity: String?
    let resetsAt: String?
    let isActive: Bool?
}

private struct RawLegacyWindow: Decodable {
    let utilization: LenientInt?
    let resetsAt: String?
}

private struct RawExtraUsage: Decodable {
    let isEnabled: Bool?
    let monthlyLimit: LenientInt?
    let usedCredits: LenientInt?
    let utilization: LenientInt?
    let currency: String?
    let decimalPlaces: LenientInt?
    let disabledReason: String?
}
