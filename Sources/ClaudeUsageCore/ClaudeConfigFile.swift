import Foundation

/// The one place that knows where Claude Code keeps its config.
///
/// This is the app's entire I/O surface — deliberately tiny, and deliberately
/// separate from `UsageDecoder` so that all the interesting logic stays pure
/// and testable. Note what is *not* here: no network client, no keychain
/// access, no credentials. The app only ever reads one file.
public enum ClaudeConfigFile {
    public static var defaultURL: URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".claude.json")
    }

    public static func exists(at url: URL = defaultURL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Reads the config. Uncoordinated by design: Claude Code rewrites this
    /// file constantly, so a torn read is expected and surfaces as
    /// `UsageDecodingError.malformedJSON`, which callers treat as "keep the
    /// last good snapshot" rather than as a failure.
    public static func read(from url: URL = defaultURL) throws -> Data {
        try Data(contentsOf: url)
    }
}
