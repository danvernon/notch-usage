import ClaudeUsageCore
import Foundation

/// One row in the expanded panel's model list.
///
/// Merges three sources that each know something different:
/// - the **catalogue** knows a model exists and is reachable;
/// - the **official payload** may carry a real per-model limit window (Max
///   plans only — these come back null on Pro);
/// - the **transcripts** know what was actually spent.
///
/// `officialWindow` is preferred wherever present; `burn` is the fallback, and
/// the UI labels which one it is showing so an estimate is never mistaken for a
/// limit.
struct ModelRow: Identifiable, Equatable {
    let slug: String
    let name: String
    let provider: ModelProvider
    let isUsable: Bool
    /// Real limit window for this model, when the plan provides one.
    let officialWindow: LimitWindow?
    let burn5h: ModelBurn?
    let burn7d: ModelBurn?

    var id: String { slug }
    var shortName: String { ProviderBrand.shortName(name, provider: provider) }
    var hasActivity: Bool { (burn7d?.tokens.weighted ?? 0) > 0 }
    var weighted7d: Int { burn7d?.tokens.weighted ?? 0 }
    var weighted5h: Int { burn5h?.tokens.weighted ?? 0 }
}

enum ModelRowBuilder {
    /// Which official window, if any, describes a given model slug.
    ///
    /// Anthropic names these by family (`weekly_opus`, `weekly_sonnet`) rather
    /// than by exact model id, so this matches on family.
    static func officialWindow(for slug: String, in snapshot: UsageSnapshot?) -> LimitWindow? {
        guard let snapshot else { return nil }
        let lower = slug.lowercased()

        for window in snapshot.windows {
            switch window.kind {
            case "weekly_opus" where lower.contains("opus"): return window
            case "weekly_sonnet" where lower.contains("sonnet"): return window
            default: continue
            }
        }
        return nil
    }

    static func rows(
        catalogue: [ModelInfo],
        burns5h: [ModelBurn],
        burns7d: [ModelBurn],
        snapshot: UsageSnapshot?
    ) -> [ModelRow] {
        let by5h = Dictionary(burns5h.map { ($0.model, $0) }, uniquingKeysWith: { first, _ in first })
        let by7d = Dictionary(burns7d.map { ($0.model, $0) }, uniquingKeysWith: { first, _ in first })

        var rows: [String: ModelRow] = [:]

        for model in catalogue {
            rows[model.slug] = ModelRow(
                slug: model.slug,
                name: model.name,
                provider: model.provider,
                isUsable: model.isUsable,
                officialWindow: officialWindow(for: model.slug, in: snapshot),
                burn5h: by5h[model.slug],
                burn7d: by7d[model.slug]
            )
        }

        // A model can appear in transcripts without appearing in any catalogue —
        // an older model, or one used before a provider was reconfigured. Those
        // still represent real spend, so they get a row with an inferred brand.
        for burn in burns7d where rows[burn.model] == nil {
            rows[burn.model] = ModelRow(
                slug: burn.model,
                name: burn.model,
                provider: ModelProvider.infer(fromSlug: burn.model),
                isUsable: false,
                officialWindow: officialWindow(for: burn.model, in: snapshot),
                burn5h: by5h[burn.model],
                burn7d: by7d[burn.model]
            )
        }

        return rows.values.sorted { lhs, rhs in
            // Models you actually used, heaviest first; then the rest by name.
            if lhs.hasActivity != rhs.hasActivity { return lhs.hasActivity }
            if lhs.hasActivity { return lhs.weighted7d > rhs.weighted7d }
            if lhs.isUsable != rhs.isUsable { return lhs.isUsable }
            return lhs.name < rhs.name
        }
    }
}
