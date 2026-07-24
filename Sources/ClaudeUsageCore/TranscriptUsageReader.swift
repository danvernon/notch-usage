import Foundation

/// Incrementally reads Claude Code's transcripts to derive per-model usage.
///
/// The transcript directory is large (~127MB here) and append-only, so it is
/// read like a log tail rather than re-parsed:
///
/// - files untouched since the retention cutoff are never opened;
/// - each file is read only from the byte offset last seen;
/// - offsets stop at the final complete newline, so a partially-written line is
///   re-read next pass instead of being parsed as truncated JSON.
///
/// An actor because it owns mutable offset state and does blocking file I/O —
/// neither belongs on the main thread.
public actor TranscriptUsageReader {
    public static var defaultRoot: URL {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
    }

    private let root: URL
    private let retention: TimeInterval
    private var offsets: [URL: UInt64] = [:]
    private var events: [TranscriptEvent] = []

    public init(root: URL = defaultRoot, retention: TimeInterval = 7 * 86_400) {
        self.root = root
        self.retention = retention
    }

    /// Number of events currently retained. Exposed for diagnostics.
    public var eventCount: Int { events.count }

    /// Reads anything appended since the last call.
    @discardableResult
    public func refresh(now: Date = .now) -> [ModelBurn] {
        let cutoff = now.addingTimeInterval(-retention)
        let active = transcriptFiles(modifiedSince: cutoff)

        for url in active {
            guard let chunk = readAppendedBytes(at: url) else { continue }
            events.append(contentsOf: TranscriptParser.events(from: chunk))
        }

        events.removeAll { $0.timestamp < cutoff }

        // Forget offsets for files that have aged out of the window. Without
        // this the dictionary grows for the life of the process, retaining a
        // URL for every transcript ever seen — a slow leak on a machine with
        // hundreds of sessions.
        let activeSet = Set(active)
        offsets = offsets.filter { activeSet.contains($0.key) }

        return TranscriptParser.burns(from: events, since: cutoff)
    }

    public func burns(since cutoff: Date) -> [ModelBurn] {
        TranscriptParser.burns(from: events, since: cutoff)
    }

    // MARK: - Filesystem

    private func transcriptFiles(modifiedSince cutoff: Date) -> [URL] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }

        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            // A file untouched since the cutoff cannot contain events inside
            // the window, so it is never opened.
            guard let modified = values?.contentModificationDate, modified >= cutoff else {
                continue
            }
            results.append(url)
        }
        return results
    }

    /// Returns bytes appended since the last read, advancing the stored offset
    /// only as far as the last complete line.
    private func readAppendedBytes(at url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        var start = offsets[url] ?? 0

        // Truncated or rotated: start over rather than reading garbage.
        if size < start { start = 0 }
        guard size > start else {
            offsets[url] = size
            return nil
        }

        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }

        // Only consume up to the last newline; the remainder is an incomplete
        // line still being written.
        guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else {
            return nil  // no complete line yet; offset stays put
        }

        let consumed = data[..<data.index(after: lastNewline)]
        offsets[url] = start + UInt64(consumed.count)
        return Data(consumed)
    }
}
