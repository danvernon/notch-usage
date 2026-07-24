import Foundation

/// Anthropic's own assessment of how close a limit is to being hit.
///
/// Decoded leniently: the server owns this vocabulary and can add cases
/// without warning, so an unrecognised value degrades to `.normal` rather
/// than failing the whole decode.
public enum Severity: String, Sendable, Equatable, CaseIterable {
    case normal
    case warning
    case critical

    public init(lenient raw: String?) {
        self = Severity(rawValue: raw?.lowercased() ?? "") ?? .normal
    }
}

/// A single usage limit window, decoded generically from the `limits[]` array.
///
/// Deliberately *not* modelled as a fixed set of known windows: the payload
/// carries many null, plan-gated buckets (`seven_day_opus`, `tangelo`,
/// `nimbus_quill`…). Decoding generically means a plan upgrade or a new
/// server-side limit type simply appears, with no app update required.
public struct LimitWindow: Sendable, Equatable, Identifiable {
    public let kind: String
    public let group: String
    public let percent: Int
    public let severity: Severity
    public let resetsAt: Date?
    public let isActive: Bool

    public var id: String { kind }

    public init(
        kind: String,
        group: String,
        percent: Int,
        severity: Severity,
        resetsAt: Date?,
        isActive: Bool
    ) {
        self.kind = kind
        self.group = group
        self.percent = percent
        self.severity = severity
        self.resetsAt = resetsAt
        self.isActive = isActive
    }

    /// Short label for the collapsed strip, e.g. `5h`, `7d`, `7d Opus`.
    public var shortLabel: String {
        switch kind {
        case "session": return "5h"
        case "weekly_all": return "7d"
        case "weekly_opus": return "7d Opus"
        case "weekly_sonnet": return "7d Sonnet"
        case "weekly_oauth_apps": return "7d Apps"
        default:
            // Unknown server-side kind: humanise rather than hide it.
            return kind.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// How much of the allowance is left, which is what the UI shows: users
    /// think in "how much can I still do", not "how much have I burned".
    ///
    /// Kept separate from the stored `percent` because the wire format from
    /// both vendors reports *used*, so the model stays faithful to the source
    /// and only the presentation inverts.
    ///
    /// Returns nil once the window has expired. An expired window only ever
    /// comes from stale fallback data (live sources roll windows over), and
    /// the honest inversion — "reset, so 100% left" — was observed presenting
    /// a rate-limited fallback as a full allowance. No number beats a wrong
    /// number; callers render nil as "—".
    public func remainingPercent(now: Date) -> Int? {
        hasExpired(now: now) ? nil : max(0, 100 - percent)
    }

    /// True once the window's reset time has passed, which means the cached
    /// `percent` describes a window that no longer exists.
    public func hasExpired(now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }

    /// Severity to actually paint with.
    ///
    /// An expired window's cached severity is actively misleading — a stale
    /// `.critical` at 93% whose window reset days ago would scream red about
    /// a limit that is really back to zero. Expired windows always read
    /// `.normal`.
    public func displaySeverity(now: Date) -> Severity {
        hasExpired(now: now) ? .normal : severity
    }

    /// Time remaining until reset, or nil if expired/unknown.
    public func timeUntilReset(now: Date) -> TimeInterval? {
        guard let resetsAt, resetsAt > now else { return nil }
        return resetsAt.timeIntervalSince(now)
    }
}
