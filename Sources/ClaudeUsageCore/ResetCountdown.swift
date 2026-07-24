import Foundation

/// Compact duration formatting for the notch strip.
///
/// Matches the reference design's `4h11m` / `6d12h` style: always two units,
/// widest first, so the label stays a predictable width and the strip does not
/// jitter as numbers tick down.
///
/// Note the deliberate minute granularity — nothing here renders seconds, which
/// is what lets the UI refresh on a 60s timer instead of every frame.
public enum ResetCountdown {
    /// Formats a remaining interval, or returns nil if it has already elapsed.
    public static func format(_ interval: TimeInterval) -> String? {
        guard interval > 0 else { return nil }

        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes / 60) % 24
        let minutes = totalMinutes % 60

        if days > 0 { return "\(days)d\(hours)h" }
        if hours > 0 { return "\(hours)h\(minutes)m" }
        if minutes > 0 { return "\(minutes)m" }
        return "<1m"
    }

    public static func format(until date: Date, now: Date) -> String? {
        format(date.timeIntervalSince(now))
    }
}

/// Human phrasing for how old the cached data is, e.g. `2d ago`.
///
/// Kept separate from `ResetCountdown` because it rounds to a single unit —
/// "2d ago" is the right precision for a caveat; "2d4h ago" implies a
/// confidence the number does not deserve.
public enum RelativeAge {
    public static func describe(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        if seconds < 60 { return "just now" }

        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)m ago" }

        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }

        return "\(hours / 24)d ago"
    }
}
