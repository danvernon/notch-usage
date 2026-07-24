import Foundation

public enum ModelProvider: String, Sendable, CaseIterable {
    case claude
    case openai
    case xai
    case cursor
    case opencode
    case unknown

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .openai: return "OpenAI"
        case .xai: return "xAI"
        case .cursor: return "Cursor"
        case .opencode: return "OpenCode"
        case .unknown: return "Other"
        }
    }

    /// Maps a T3 agent cache filename to its provider.
    static func from(cacheFileName name: String) -> ModelProvider {
        switch name {
        case "claudeAgent.json": return .claude
        case "codex.json": return .openai
        case "grok.json": return .xai
        case "cursor.json": return .cursor
        case "opencode.json": return .opencode
        default: return .unknown
        }
    }

    /// Best-effort provider for a model slug seen in a transcript, used when a
    /// model appears in usage data but not in any agent catalogue.
    public static func infer(fromSlug slug: String) -> ModelProvider {
        let lower = slug.lowercased()
        if lower.hasPrefix("claude") || lower.contains("opus") || lower.contains("sonnet")
            || lower.contains("haiku") || lower.contains("fable") {
            return .claude
        }
        if lower.hasPrefix("gpt") || lower.hasPrefix("o1") || lower.hasPrefix("o3")
            || lower.contains("codex") {
            return .openai
        }
        if lower.contains("grok") { return .xai }
        return .unknown
    }
}

public struct ModelInfo: Sendable, Equatable, Identifiable {
    public let slug: String
    public let name: String
    public let provider: ModelProvider
    public let isInstalled: Bool
    public let isAuthenticated: Bool
    /// Set for models gated behind pay-as-you-go credits rather than the plan.
    public let requiresCredits: Bool

    public var id: String { slug }
    public var isUsable: Bool { isInstalled && isAuthenticated }

    public init(
        slug: String,
        name: String,
        provider: ModelProvider,
        isInstalled: Bool,
        isAuthenticated: Bool,
        requiresCredits: Bool = false
    ) {
        self.slug = slug
        self.name = name
        self.provider = provider
        self.isInstalled = isInstalled
        self.isAuthenticated = isAuthenticated
        self.requiresCredits = requiresCredits
    }
}

/// Discovers which models this machine can actually reach.
///
/// Reads the agent caches written by the host IDE (`~/.t3/caches/*.json`), each
/// of which describes one provider: whether it is installed, whether it is
/// authenticated, and which models it exposes. Absent that directory the
/// catalogue is simply empty — model chips are additive, never required.
public enum ModelCatalog {
    public static var defaultCachesDirectory: URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/caches")
    }

    public static func load(from directory: URL = defaultCachesDirectory) -> [ModelInfo] {
        guard
            let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return [] }

        return names
            .filter { $0.hasSuffix(".json") }
            .sorted()
            .flatMap { name -> [ModelInfo] in
                guard let data = try? Data(contentsOf: directory.appendingPathComponent(name))
                else { return [] }
                return parse(data, fileName: name)
            }
    }

    /// Split out from disk access so the shape can be tested against fixtures.
    public static func parse(_ data: Data, fileName: String) -> [ModelInfo] {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }

        let provider = ModelProvider.from(cacheFileName: fileName)
        let installed = root["installed"] as? Bool ?? false
        let authStatus = (root["auth"] as? [String: Any])?["status"] as? String
        let authenticated = authStatus == "authenticated"

        let models = root["models"] as? [[String: Any]] ?? []
        return models.compactMap { entry in
            guard let slug = entry["slug"] as? String else { return nil }
            return ModelInfo(
                slug: slug,
                name: entry["name"] as? String ?? slug,
                provider: provider,
                isInstalled: installed,
                isAuthenticated: authenticated
            )
        }
    }
}
