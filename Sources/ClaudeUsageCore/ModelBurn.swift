import Foundation

/// Token counts for a single assistant message.
public struct TokenCounts: Sendable, Equatable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheCreation: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheCreation: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            cacheCreation: lhs.cacheCreation + rhs.cacheCreation
        )
    }

    /// Everything the model processed or produced.
    public var total: Int { input + output + cacheRead + cacheCreation }

    /// Excludes cache reads, which are billed at a small fraction of input
    /// rates. Including them makes heavy-cache sessions look enormously more
    /// expensive than they are — for long agent sessions cache reads routinely
    /// dominate raw totals by an order of magnitude.
    public var weighted: Int { input + output + cacheCreation }
}

/// One model's aggregated activity over a time window.
///
/// Derived from local transcripts, so this is **observed usage, not an official
/// limit**. It answers "what have I been spending this on?", which is precisely
/// the question the official payload cannot answer on plans where the
/// per-model buckets come back null.
public struct ModelBurn: Sendable, Equatable, Identifiable {
    public let model: String
    public let tokens: TokenCounts
    public let messageCount: Int
    public let firstSeen: Date
    public let lastSeen: Date

    public var id: String { model }

    public init(
        model: String,
        tokens: TokenCounts,
        messageCount: Int,
        firstSeen: Date,
        lastSeen: Date
    ) {
        self.model = model
        self.tokens = tokens
        self.messageCount = messageCount
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }

    /// Share of a total, for a relative bar. Returns 0 rather than NaN when the
    /// denominator is zero — a fresh window with no activity is normal.
    public func share(of total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, Double(tokens.weighted) / Double(total))
    }
}

/// Compact token formatting: `1.2M`, `847k`, `312`.
public enum TokenFormat {
    public static func short(_ count: Int) -> String {
        switch count {
        case ..<1_000:
            return "\(count)"
        case ..<1_000_000:
            return String(format: "%.0fk", Double(count) / 1_000)
        default:
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }
}
