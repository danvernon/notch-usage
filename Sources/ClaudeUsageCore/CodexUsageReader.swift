import Foundation

/// Reads ChatGPT/Codex subscription usage from Codex CLI's session logs.
///
/// Codex records a `token_count` event containing a `rate_limits` block on
/// (almost) every turn, giving official `used_percent`, window length and reset
/// time straight from OpenAI. There is no local config cache to read, and no
/// endpoint call needed — the numbers are already on disk.
///
/// The read is deliberately cheap: only the newest rollout file is opened, and
/// only its **tail**. Session logs grow to many megabytes, and the value we
/// want is always the most recent occurrence, so scanning from the end is both
/// correct and fast.
public enum CodexUsageReader {
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// How much of the newest log to inspect. Comfortably more than one
    /// `token_count` event, small enough to read instantly.
    static let tailByteCount = 512 * 1024

    /// How many of the most-recently-touched session files to consider.
    /// Concurrent Codex sessions (parallel agents, multiple terminals) each
    /// track rate limits independently, and were observed disagreeing by
    /// nearly 100 percentage points within minutes of each other — so trusting
    /// a single "newest" file is not reliable.
    static let candidateFileCount = 10

    /// Only consider files touched within this horizon.
    ///
    /// Eight days — just past the longest (weekly) window — and deliberately
    /// not shorter. The key property of this data is that usage within a
    /// window only goes up, so a reading stays valid as a *lower bound* until
    /// its `resets_at` passes. A capped session goes quiet the moment you stop
    /// using it (there is nothing left to write), and an aggressive mtime
    /// cutoff ages out exactly the reading that matters most: with a 15-minute
    /// horizon, a quiet capped session vanished while a fresh session on a
    /// rolled-over counter kept writing `used: 0` — showing a full allowance
    /// to a user who was actually capped. Expiry filtering below, not file
    /// age, is what retires a reading.
    static let candidateWindow: TimeInterval = 8 * 86_400

    public static func load(root: URL = defaultRoot, now: Date = .now) -> ProviderUsage? {
        let readings = recentRollouts(in: root, since: now.addingTimeInterval(-candidateWindow))
            .prefix(candidateFileCount)
            .compactMap { url -> ProviderUsage? in
                guard let data = tail(of: url, byteCount: tailByteCount) else { return nil }
                return parse(tail: data, now: now)
            }
        guard !readings.isEmpty else { return nil }

        // Merge across sessions: keep, per window kind, the most conservative
        // reading among windows that have not yet reset. Under-promising
        // availability is far less harmful than over-promising it — "plenty
        // left" while a parallel session already hit the cap is exactly the
        // failure this app exists to avoid. Once a capped window's reset time
        // passes, its reading drops out here and the fresh counter takes over.
        var bestByKind: [String: LimitWindow] = [:]
        for reading in readings {
            for window in reading.windows where !window.hasExpired(now: now) {
                if let current = bestByKind[window.kind], current.percent >= window.percent {
                    continue
                }
                bestByKind[window.kind] = window
            }
        }
        guard !bestByKind.isEmpty else { return nil }

        let newest = readings.max { $0.fetchedAt < $1.fetchedAt }!
        return ProviderUsage(
            provider: .openai,
            windows: Array(bestByKind.values),
            planType: newest.planType,
            fetchedAt: newest.fetchedAt,
            origin: .logged,
            creditBalance: newest.creditBalance
        )
    }

    // MARK: - File selection

    static func recentRollouts(in root: URL, since cutoff: Date) -> [URL] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }

        var matches: [(url: URL, modified: Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl",
                  url.lastPathComponent.hasPrefix("rollout-")
            else { continue }

            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate, modified >= cutoff
            else { continue }

            matches.append((url, modified))
        }
        return matches.sorted { $0.modified > $1.modified }.map(\.url)
    }

    static func tail(of url: URL, byteCount: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(byteCount) ? size - UInt64(byteCount) : 0
        try? handle.seek(toOffset: start)
        return try? handle.readToEnd()
    }

    // MARK: - Parsing

    /// Scans a tail for the **last** rate-limit report it contains.
    public static func parse(tail data: Data, now: Date) -> ProviderUsage? {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)

        // Reverse order: the most recent report wins, and we stop immediately.
        for line in lines.reversed() {
            guard line.count > 40,
                  Data(line).firstRange(of: Data("rate_limits".utf8)) != nil,
                  let usage = providerUsage(fromLine: Data(line), now: now)
            else { continue }
            return usage
        }
        return nil
    }

    static func providerUsage(fromLine line: Data, now: Date) -> ProviderUsage? {
        guard
            let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let payload = root["payload"] as? [String: Any],
            let limits = payload["rate_limits"] as? [String: Any]
        else { return nil }

        var windows: [LimitWindow] = []
        for key in ["primary", "secondary"] {
            guard let bucket = limits[key] as? [String: Any] else { continue }
            if let window = limitWindow(from: bucket) { windows.append(window) }
        }
        guard !windows.isEmpty else { return nil }

        // The event's own timestamp is when OpenAI produced these figures.
        let fetchedAt = (root["timestamp"] as? String).flatMap(ISO8601Lenient.date(from:)) ?? now

        let credits = limits["credits"] as? [String: Any]
        return ProviderUsage(
            provider: .openai,
            windows: windows,
            planType: limits["plan_type"] as? String,
            fetchedAt: fetchedAt,
            origin: .logged,
            creditBalance: credits?["balance"] as? String
        )
    }

    private static func limitWindow(from bucket: [String: Any]) -> LimitWindow? {
        guard let usedPercent = doubleValue(bucket["used_percent"]) else { return nil }

        let percent = Int(usedPercent.rounded())
        let windowMinutes = doubleValue(bucket["window_minutes"]) ?? 0

        // Codex reports window length in minutes rather than naming the window,
        // so map it onto the same vocabulary Anthropic uses. Anything under a
        // day is treated as the rolling session window.
        let kind: String
        let group: String
        if windowMinutes >= 8 * 24 * 60 {
            kind = "monthly_all"
            group = "monthly"
        } else if windowMinutes >= 24 * 60 {
            kind = "weekly_all"
            group = "weekly"
        } else {
            kind = "session"
            group = "session"
        }

        // `resets_at` is unix epoch seconds here, not an ISO string.
        let resetsAt = doubleValue(bucket["resets_at"]).map { Date(timeIntervalSince1970: $0) }

        return LimitWindow(
            kind: kind,
            group: group,
            percent: percent,
            severity: SeverityHeuristic.forPercent(percent),
            resetsAt: resetsAt,
            isActive: false
        )
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let double = any as? Double { return double }
        if let int = any as? Int { return Double(int) }
        return nil
    }
}
