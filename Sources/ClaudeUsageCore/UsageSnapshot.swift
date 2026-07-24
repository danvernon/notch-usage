import Foundation

/// An immutable view of subscription usage at a point in time.
///
/// Everything the UI needs, with no reference to where it came from — the
/// decoder produces these from `~/.claude.json` today, and a live API provider
/// could produce them tomorrow without the UI changing.
public struct UsageSnapshot: Sendable, Equatable {
    /// When Claude Code last refreshed the cache (from `fetchedAtMs`).
    public let fetchedAt: Date
    /// Which account the cache belongs to. Used to detect a stale cache left
    /// behind by a previous login.
    public let accountUUID: String?
    public let windows: [LimitWindow]
    public let extraUsage: ExtraUsage?

    public init(
        fetchedAt: Date,
        accountUUID: String?,
        windows: [LimitWindow],
        extraUsage: ExtraUsage?
    ) {
        self.fetchedAt = fetchedAt
        self.accountUUID = accountUUID
        self.windows = windows
        self.extraUsage = extraUsage
    }

    public func age(now: Date) -> DataAge {
        DataAge(fetchedAt: fetchedAt, now: now)
    }

    public func window(kind: String) -> LimitWindow? {
        windows.first { $0.kind == kind }
    }

    /// The rolling session window (Anthropic calls it `session`; users call it
    /// the 5-hour limit).
    public var sessionWindow: LimitWindow? { window(kind: "session") }

    /// The all-models weekly window.
    public var weeklyWindow: LimitWindow? { window(kind: "weekly_all") }

    /// Windows for the collapsed strip, in reading order, with the two headline
    /// windows pinned first and any plan-specific extras following.
    public var orderedWindows: [LimitWindow] {
        let priority = ["session", "weekly_all"]
        let pinned = priority.compactMap { window(kind: $0) }
        let rest = windows
            .filter { !priority.contains($0.kind) }
            .sorted { $0.kind < $1.kind }
        return pinned + rest
    }

    /// The window a user is most likely in danger of hitting: highest
    /// percentage among windows that have not already reset.
    public func mostConstrainedWindow(now: Date) -> LimitWindow? {
        windows
            .filter { !$0.hasExpired(now: now) }
            .max { $0.percent < $1.percent }
    }
}
