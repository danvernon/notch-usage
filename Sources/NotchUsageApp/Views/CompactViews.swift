import ClaudeUsageCore
import SwiftUI

/// The service's name in its brand colour — the compact strip's whole identity
/// system. At this size a word beats any mark for legibility.
private struct ProviderName: View {
    let provider: ModelProvider

    var body: some View {
        Text(ProviderBrand.serviceName(for: provider))
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(ProviderBrand.color(for: provider))
            .lineLimit(1)
    }
}

/// One provider's headline reading: name plus percentage left.
///
/// A window with no trustworthy figure (expired fallback data) renders as "—"
/// rather than a number — the strip must never over-promise allowance it can't
/// verify.
private struct ProviderSummary: View {
    let usage: ProviderUsage
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            ProviderName(provider: usage.provider)
            if let window = usage.headlineWindow(now: now) {
                if let remaining = window.remainingPercent(now: now) {
                    PercentLabel(
                        percent: remaining,
                        color: UsageStyle.color(for: window, provider: usage.provider, now: now)
                    )
                } else {
                    Text("—")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Left of the physical notch: the first provider (Claude, when present).
struct CompactLeadingView: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        HStack(spacing: 5) {
            if let primary = store.primaryProvider {
                ProviderSummary(usage: primary, now: store.now)
            } else {
                Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .opacity(UsageStyle.opacity(stale: store.showsStalenessWarning))
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Right of the physical notch: the second provider when one exists, otherwise
/// the first provider's weekly window so a single-provider setup still shows
/// both horizons.
struct CompactTrailingView: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        HStack(spacing: 5) {
            if let secondary = store.secondaryProvider {
                ProviderSummary(usage: secondary, now: store.now)
            } else if let window = store.weeklyWindow {
                Text(window.shortLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                if let remaining = window.remainingPercent(now: store.now) {
                    PercentLabel(
                        percent: remaining,
                        color: UsageStyle.color(for: window, provider: .claude, now: store.now)
                    )
                } else {
                    Text("—")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .opacity(UsageStyle.opacity(stale: store.showsStalenessWarning))
        .padding(.trailing, 4)
        .accessibilityElement(children: .combine)
    }
}
