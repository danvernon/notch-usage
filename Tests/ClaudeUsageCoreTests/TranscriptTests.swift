import Foundation
import Testing

@testable import ClaudeUsageCore

private func iso(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)!
}

/// Mirrors the real transcript shape, including the millisecond-precision `Z`
/// timestamps Claude Code writes.
private func line(
    model: String,
    at timestamp: String,
    input: Int = 10,
    output: Int = 20,
    cacheRead: Int = 100,
    cacheCreation: Int = 5
) -> String {
    """
    {"type":"assistant","timestamp":"\(timestamp)","message":{"model":"\(model)",\
    "usage":{"input_tokens":\(input),"output_tokens":\(output),\
    "cache_read_input_tokens":\(cacheRead),"cache_creation_input_tokens":\(cacheCreation)}}}
    """
}

@Suite("TranscriptParser")
struct TranscriptParserTests {
    @Test("extracts model, timestamp and token counts")
    func parsesLine() throws {
        let event = try #require(
            TranscriptParser.event(fromLine: Data(line(model: "claude-opus-4-8", at: "2026-07-22T21:00:26.740Z").utf8))
        )
        #expect(event.model == "claude-opus-4-8")
        #expect(event.timestamp == iso("2026-07-22T21:00:26Z").addingTimeInterval(0.740))
        #expect(event.tokens.input == 10)
        #expect(event.tokens.output == 20)
        #expect(event.tokens.cacheRead == 100)
        #expect(event.tokens.cacheCreation == 5)
    }

    @Test("skips lines with no usage block")
    func skipsNonUsageLines() {
        let jsonl = """
            {"type":"user","timestamp":"2026-07-22T21:00:00.000Z","message":{"content":"hello"}}
            {"type":"assistant","timestamp":"2026-07-22T21:00:01.000Z","message":{"model":"x"}}
            \(line(model: "claude-opus-4-8", at: "2026-07-22T21:00:02.000Z"))
            """
        #expect(TranscriptParser.events(from: Data(jsonl.utf8)).count == 1)
    }

    @Test("ignores synthetic turns and zero-token turns")
    func ignoresNoise() {
        let jsonl = """
            \(line(model: "<synthetic>", at: "2026-07-22T21:00:00.000Z"))
            \(line(model: "claude-opus-4-8", at: "2026-07-22T21:00:01.000Z", input: 0, output: 0, cacheRead: 0, cacheCreation: 0))
            """
        #expect(TranscriptParser.events(from: Data(jsonl.utf8)).isEmpty)
    }

    @Test("survives a malformed line without losing the rest")
    func survivesGarbage() {
        let jsonl = """
            {"usage": not json at all
            \(line(model: "claude-sonnet-5", at: "2026-07-22T21:00:02.000Z"))
            """
        #expect(TranscriptParser.events(from: Data(jsonl.utf8)).count == 1)
    }

    @Test("aggregates per model and sorts heaviest first")
    func aggregates() {
        let jsonl = [
            line(model: "claude-sonnet-5", at: "2026-07-22T21:00:00.000Z", input: 1, output: 1, cacheRead: 0, cacheCreation: 0),
            line(model: "claude-opus-4-8", at: "2026-07-22T21:00:01.000Z", input: 100, output: 100, cacheRead: 0, cacheCreation: 0),
            line(model: "claude-opus-4-8", at: "2026-07-22T22:00:00.000Z", input: 50, output: 50, cacheRead: 0, cacheCreation: 0),
        ].joined(separator: "\n")

        let burns = TranscriptParser.burns(
            from: TranscriptParser.events(from: Data(jsonl.utf8)),
            since: iso("2026-07-22T00:00:00Z")
        )

        #expect(burns.count == 2)
        #expect(burns[0].model == "claude-opus-4-8")
        #expect(burns[0].messageCount == 2)
        #expect(burns[0].tokens.input == 150)
        #expect(burns[1].model == "claude-sonnet-5")
    }

    @Test("excludes events older than the window")
    func windowing() {
        let jsonl = [
            line(model: "claude-opus-4-8", at: "2026-07-01T10:00:00.000Z"),
            line(model: "claude-sonnet-5", at: "2026-07-22T10:00:00.000Z"),
        ].joined(separator: "\n")

        let burns = TranscriptParser.burns(
            from: TranscriptParser.events(from: Data(jsonl.utf8)),
            since: iso("2026-07-20T00:00:00Z")
        )
        #expect(burns.map(\.model) == ["claude-sonnet-5"])
    }

    /// Cache reads routinely dwarf every other count in long agent sessions;
    /// including them would make cheap cached turns look like the biggest spend.
    @Test("weighted totals exclude cache reads")
    func weightedExcludesCacheReads() {
        let tokens = TokenCounts(input: 10, output: 20, cacheRead: 5_000, cacheCreation: 5)
        #expect(tokens.total == 5_035)
        #expect(tokens.weighted == 35)
    }
}

@Suite("TokenFormat")
struct TokenFormatTests {
    @Test("abbreviates by magnitude", arguments: [
        (312, "312"),
        (1_500, "2k"),
        (847_000, "847k"),
        (1_240_000, "1.2M"),
    ])
    func formats(count: Int, expected: String) {
        #expect(TokenFormat.short(count) == expected)
    }
}

@Suite("ModelCatalog")
struct ModelCatalogTests {
    private let claudeCache = Data("""
        {"displayName":"Claude Code","installed":true,"auth":{"status":"authenticated"},
         "models":[{"slug":"claude-opus-4-8","name":"Claude Opus 4.8"},
                   {"slug":"claude-sonnet-5","name":"Claude Sonnet 5"}]}
        """.utf8)

    @Test("reads models, provider and auth state from an agent cache")
    func parsesClaudeCache() {
        let models = ModelCatalog.parse(claudeCache, fileName: "claudeAgent.json")
        #expect(models.count == 2)
        #expect(models[0].provider == .claude)
        #expect(models[0].name == "Claude Opus 4.8")
        #expect(models[0].isUsable)
    }

    @Test("an uninstalled provider yields unusable models")
    func unusableWhenNotInstalled() {
        let cache = Data("""
            {"installed":false,"models":[{"slug":"grok-build","name":"Grok Build"}]}
            """.utf8)
        let models = ModelCatalog.parse(cache, fileName: "grok.json")
        #expect(models[0].provider == .xai)
        #expect(models[0].isUsable == false)
    }

    @Test("maps cache filenames to providers", arguments: [
        ("claudeAgent.json", ModelProvider.claude),
        ("codex.json", ModelProvider.openai),
        ("grok.json", ModelProvider.xai),
        ("cursor.json", ModelProvider.cursor),
        ("mystery.json", ModelProvider.unknown),
    ])
    func providerMapping(file: String, expected: ModelProvider) {
        #expect(ModelProvider.from(cacheFileName: file) == expected)
    }

    /// Models can appear in transcripts without appearing in any catalogue,
    /// so slugs must still resolve to a brand.
    @Test("infers provider from a bare slug", arguments: [
        ("claude-opus-4-8", ModelProvider.claude),
        ("claude-fable-5", ModelProvider.claude),
        ("gpt-5.6-sol", ModelProvider.openai),
        ("grok-build", ModelProvider.xai),
        ("llama-3", ModelProvider.unknown),
    ])
    func slugInference(slug: String, expected: ModelProvider) {
        #expect(ModelProvider.infer(fromSlug: slug) == expected)
    }

    @Test("garbage yields an empty catalogue rather than throwing")
    func handlesGarbage() {
        #expect(ModelCatalog.parse(Data("nope".utf8), fileName: "claudeAgent.json").isEmpty)
    }
}
