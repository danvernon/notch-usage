import ClaudeUsageCore
import SwiftUI

struct ProvidersSection: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Subscriptions")
                .font(.system(size: 12, weight: .semibold))

            ForEach(store.providers) { usage in
                ProviderCard(
                    usage: usage,
                    topModel: store.topModel(for: usage.provider),
                    now: store.now
                )
            }
        }
    }
}

private struct ProviderCard: View {
    let usage: ProviderUsage
    let topModel: ModelRow?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            ForEach(usage.orderedWindows) { window in
                WindowLine(window: window, provider: usage.provider, now: now)
            }
            if let detail { detailLine(detail) }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.03))
        )
    }

    private var header: some View {
        HStack(spacing: 7) {
            // The name in brand colour is the identity — no logo mark.
            Text(ProviderBrand.serviceName(for: usage.provider))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ProviderBrand.color(for: usage.provider))

            if let plan = usage.planType {
                Text(plan.uppercased())
                    .font(.system(size: 8, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        ProviderBrand.color(for: usage.provider).opacity(0.22),
                        in: Capsule()
                    )
            }

            Spacer()
            freshness
        }
    }

    /// Distinguishes "fetched from the vendor just now" from "last written to a
    /// local log some time ago" — they warrant different confidence.
    @ViewBuilder
    private var freshness: some View {
        let age = usage.age(now: now)
        if usage.origin == .live {
            HStack(spacing: 3) {
                Circle().fill(.green).frame(width: 5, height: 5)
                Text("live").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        } else {
            Text(RelativeAge.describe(age.seconds))
                .font(.system(size: 9))
                .foregroundStyle(
                    age.needsStalenessWarning
                        ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary)
                )
        }
    }

    private var detail: String? {
        guard let topModel, topModel.hasActivity else { return nil }
        return "\(topModel.shortName) · \(TokenFormat.short(topModel.weighted7d)) tokens 7d"
    }

    private func detailLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
    }
}

private struct WindowLine: View {
    let window: LimitWindow
    let provider: ModelProvider
    let now: Date

    private var remaining: Int? { window.remainingPercent(now: now) }
    private var tint: Color { UsageStyle.color(for: window, provider: provider, now: now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.shortLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .leading)

                if let remaining {
                    Text("\(remaining)%")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(tint)
                    Text("left")
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                } else {
                    // Expired fallback data: the true figure is unknown, and
                    // "100% left" here once hid a hit limit.
                    Text("—")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(resetText)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            WindowBar(percent: remaining ?? 0, color: tint)
        }
    }

    private var resetText: String {
        guard remaining != nil else { return "awaiting fresh data" }
        guard let interval = window.timeUntilReset(now: now),
              let formatted = ResetCountdown.format(interval)
        else { return "—" }
        return formatted
    }
}
