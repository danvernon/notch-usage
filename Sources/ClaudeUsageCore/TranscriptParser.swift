import Foundation

/// A single billable assistant turn, extracted from a transcript line.
public struct TranscriptEvent: Sendable, Equatable {
    public let timestamp: Date
    public let model: String
    public let tokens: TokenCounts

    public init(timestamp: Date, model: String, tokens: TokenCounts) {
        self.timestamp = timestamp
        self.model = model
        self.tokens = tokens
    }
}

/// Extracts usage events from Claude Code's JSONL transcripts.
///
/// Pure: takes bytes, returns events. All the file-walking and offset-tracking
/// lives in `TranscriptUsageReader`, so the parsing rules can be tested against
/// literal lines.
///
/// Performance matters here — the transcript directory runs to ~127MB across
/// ~100 files. Two cheap guards do most of the work:
///
/// 1. a substring pre-filter, so lines without `"usage"` are skipped before the
///    JSON parser is ever invoked (the large majority of lines);
/// 2. line-at-a-time parsing, so no whole-file document is ever materialised.
public enum TranscriptParser {
    /// Only lines containing this are worth parsing.
    private static let marker = Data("\"usage\"".utf8)

    public static func events(from data: Data) -> [TranscriptEvent] {
        var events: [TranscriptEvent] = []

        data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).forEach { line in
            // Cheap rejection before the expensive parse.
            guard line.count > 40, contains(line, marker) else { return }
            if let event = event(fromLine: Data(line)) { events.append(event) }
        }

        return events
    }

    static func event(fromLine line: Data) -> TranscriptEvent? {
        guard
            let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let message = object["message"] as? [String: Any],
            let usage = message["usage"] as? [String: Any],
            let model = message["model"] as? String,
            let timestampString = object["timestamp"] as? String,
            let timestamp = ISO8601Lenient.date(from: timestampString)
        else { return nil }

        // Synthetic entries (e.g. "<synthetic>") carry no real spend.
        guard !model.isEmpty, model != "<synthetic>" else { return nil }

        let tokens = TokenCounts(
            input: intValue(usage["input_tokens"]),
            output: intValue(usage["output_tokens"]),
            cacheRead: intValue(usage["cache_read_input_tokens"]),
            cacheCreation: intValue(usage["cache_creation_input_tokens"])
        )

        // A turn with no tokens at all tells us nothing.
        guard tokens.total > 0 else { return nil }

        return TranscriptEvent(timestamp: timestamp, model: model, tokens: tokens)
    }

    private static func intValue(_ any: Any?) -> Int {
        if let int = any as? Int { return int }
        if let double = any as? Double { return Int(double.rounded()) }
        return 0
    }

    private static func contains(_ haystack: Data.SubSequence, _ needle: Data) -> Bool {
        guard haystack.count >= needle.count else { return false }
        return haystack.firstRange(of: needle) != nil
    }

    // MARK: - Aggregation

    /// Rolls events up per model, discarding anything outside the window.
    public static func burns(from events: [TranscriptEvent], since cutoff: Date) -> [ModelBurn] {
        var totals: [String: (TokenCounts, Int, Date, Date)] = [:]

        for event in events where event.timestamp >= cutoff {
            if let existing = totals[event.model] {
                totals[event.model] = (
                    existing.0 + event.tokens,
                    existing.1 + 1,
                    min(existing.2, event.timestamp),
                    max(existing.3, event.timestamp)
                )
            } else {
                totals[event.model] = (event.tokens, 1, event.timestamp, event.timestamp)
            }
        }

        return totals
            .map { model, value in
                ModelBurn(
                    model: model,
                    tokens: value.0,
                    messageCount: value.1,
                    firstSeen: value.2,
                    lastSeen: value.3
                )
            }
            // Heaviest first — that is the question being asked.
            .sorted { $0.tokens.weighted > $1.tokens.weighted }
    }
}
