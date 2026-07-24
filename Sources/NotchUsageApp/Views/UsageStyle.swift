import ClaudeUsageCore
import SwiftUI

enum UsageStyle {
    /// Colour for a window's figures.
    ///
    /// Always the provider's brand colour, so the eye tells Claude from ChatGPT
    /// without reading a word. Urgency is carried by the number and the bar,
    /// not by recolouring: brand colours already vary in how alarming they look
    /// (Claude's orange vs ChatGPT's violet), so a red override signalled danger
    /// on a different scale per provider — 20% and 94% would have looked
    /// equally urgent for one and not the other.
    static func color(
        for window: LimitWindow,
        provider: ModelProvider,
        now: Date
    ) -> Color {
        ProviderBrand.color(for: provider)
    }

    /// Stale data is dimmed rather than hidden — still visible, visibly untrusted.
    static func opacity(stale: Bool) -> Double {
        stale ? 0.45 : 1.0
    }
}

/// A percentage rendered with fixed-width digits.
///
/// `monospacedDigit` matters more than it sounds: without it, "9%" → "10%"
/// changes the label's width, which nudges everything beside it. In a strip
/// pinned to the notch, that reads as a twitch every time usage ticks up.
struct PercentLabel: View {
    let percent: Int
    let color: Color

    var body: some View {
        Text("\(percent)%")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
    }
}

struct WindowBar: View {
    let percent: Int
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                Capsule()
                    .fill(color)
                    // Clamp: the server has no obligation to stay under 100,
                    // and an overflowing bar would draw outside the panel.
                    .frame(width: geometry.size.width * min(1, max(0, Double(percent) / 100)))
            }
        }
        .frame(height: 4)
    }
}
