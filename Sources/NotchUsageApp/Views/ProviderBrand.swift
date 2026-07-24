import ClaudeUsageCore
import SwiftUI

/// Provider identity: names and brand colours only.
///
/// No logo marks, deliberately. Hand-drawn approximations looked almost-right
/// (the worst kind of wrong), and bundling real artwork puts vendor trademarks
/// inside an MIT repo. A service's name in its brand colour identifies it just
/// as fast and carries no baggage.
enum ProviderBrand {
    static func color(for provider: ModelProvider) -> Color {
        switch provider {
        case .claude: return Color(red: 0.85, green: 0.44, blue: 0.24)   // Anthropic orange
        // The current ChatGPT app icon is violet. The old OpenAI green
        // (#10A37F) is the API/company mark, not what a user recognises in
        // their Dock — and this app is about subscriptions, not APIs.
        case .openai: return Color(red: 0.51, green: 0.38, blue: 0.96)   // ChatGPT violet
        case .xai: return Color(white: 0.92)                             // xAI black-on-white
        case .cursor: return Color(red: 0.36, green: 0.55, blue: 0.98)
        case .opencode: return Color(red: 0.20, green: 0.78, blue: 0.62)
        case .unknown: return Color(white: 0.55)
        }
    }

    /// Trims the redundant vendor prefix so labels stay legible at small sizes:
    /// "Claude Opus 4.8" becomes "Opus 4.8".
    static func shortName(_ name: String, provider: ModelProvider) -> String {
        for prefix in ["Claude ", "OpenAI ", "Grok "] where name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    /// Named for what the meter actually measures, not the vendor.
    ///
    /// Anthropic's windows are shared across Claude.ai and Claude Code, so
    /// "Claude" covers the whole subscription. OpenAI gives Codex its own
    /// windows within a ChatGPT plan (the payload's `limit_id` is "codex"),
    /// so "ChatGPT" would wrongly imply app chats burn this meter.
    static func serviceName(for provider: ModelProvider) -> String {
        switch provider {
        case .claude: return "Claude"
        case .openai: return "Codex"
        case .xai: return "Grok"
        case .cursor: return "Cursor"
        case .opencode: return "OpenCode"
        case .unknown: return "Other"
        }
    }
}
