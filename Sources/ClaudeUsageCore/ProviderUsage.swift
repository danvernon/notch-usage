import Foundation

/// One provider's subscription usage.
///
/// Reuses `LimitWindow` for the windows themselves, so expiry handling,
/// severity suppression and countdown formatting behave identically no matter
/// which vendor the figures came from. Adding a provider means writing a
/// reader, not a new UI.
public struct ProviderUsage: Sendable, Equatable, Identifiable {
    /// How trustworthy the numbers are.
    public enum Origin: Sendable, Equatable {
        /// Fetched from the vendor's API just now.
        case live
        /// Read from a local cache or log the vendor wrote.
        case logged
    }

    public let provider: ModelProvider
    public let windows: [LimitWindow]
    /// Vendor plan label, e.g. `pro`, `prolite`.
    public let planType: String?
    /// When these figures were produced by the vendor.
    public let fetchedAt: Date
    public let origin: Origin
    /// Pay-as-you-go balance, where the vendor reports one.
    public let creditBalance: String?

    public var id: String { provider.rawValue }

    public init(
        provider: ModelProvider,
        windows: [LimitWindow],
        planType: String?,
        fetchedAt: Date,
        origin: Origin,
        creditBalance: String? = nil
    ) {
        self.provider = provider
        self.windows = windows
        self.planType = planType
        self.fetchedAt = fetchedAt
        self.origin = origin
        self.creditBalance = creditBalance
    }

    public func age(now: Date) -> DataAge {
        DataAge(fetchedAt: fetchedAt, now: now)
    }

    /// Windows ordered shortest-first, so the tightest constraint reads first.
    public var orderedWindows: [LimitWindow] {
        windows.sorted { lhs, rhs in
            let order = ["session": 0, "weekly_all": 1]
            return (order[lhs.kind] ?? 2) < (order[rhs.kind] ?? 2)
        }
    }

    /// The window most worth showing in a single-line summary.
    public func headlineWindow(now: Date) -> LimitWindow? {
        windows
            .filter { !$0.hasExpired(now: now) }
            .max { $0.percent < $1.percent }
            ?? orderedWindows.first
    }

    /// Builds a snapshot of Claude usage in provider form.
    public static func claude(from snapshot: UsageSnapshot, origin: Origin, planType: String?) -> ProviderUsage {
        ProviderUsage(
            provider: .claude,
            windows: snapshot.windows,
            planType: planType,
            fetchedAt: snapshot.fetchedAt,
            origin: origin
        )
    }
}

/// Severity for vendors that report a percentage but no classification of it.
///
/// Anthropic sends its own `severity`, and that is always preferred. These
/// thresholds exist only for vendors that don't, and are chosen to match the
/// observed Anthropic behaviour (93% → critical) so the colours stay
/// consistent across providers.
public enum SeverityHeuristic {
    public static func forPercent(_ percent: Int) -> Severity {
        switch percent {
        case ..<70: return .normal
        case ..<90: return .warning
        default: return .critical
        }
    }
}
