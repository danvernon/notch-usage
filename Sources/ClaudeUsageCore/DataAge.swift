import Foundation

/// How much to trust the cached numbers.
///
/// This app reads a cache that Claude Code owns and only refreshes while it is
/// running. Staleness is therefore a normal, expected state — not an error —
/// and the UI must be able to say "as of 2 days ago" instead of silently
/// presenting expired numbers as current.
public enum DataAge: Sendable, Equatable {
    /// Refreshed within the last couple of minutes — almost certainly live.
    case fresh
    /// Older, but recent enough that the figures are still broadly useful.
    case aging(TimeInterval)
    /// Old enough that the figures should be visibly de-emphasised.
    case stale(TimeInterval)

    static let agingThreshold: TimeInterval = 2 * 60
    static let staleThreshold: TimeInterval = 60 * 60

    public init(fetchedAt: Date, now: Date) {
        // Clock skew, or a cache written "in the future", counts as fresh
        // rather than producing a negative age.
        let age = max(0, now.timeIntervalSince(fetchedAt))
        switch age {
        case ..<Self.agingThreshold: self = .fresh
        case ..<Self.staleThreshold: self = .aging(age)
        default: self = .stale(age)
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .fresh: return 0
        case .aging(let a), .stale(let a): return a
        }
    }

    /// Drives whether the UI dims the gauge and shows an explicit "as of" note.
    public var needsStalenessWarning: Bool {
        if case .stale = self { return true }
        return false
    }
}
