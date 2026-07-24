import ClaudeUsageCore
import Combine
import Foundation
import os

/// Failures here are all recoverable, so nothing is thrown to the user. Without
/// a log they would be entirely invisible, which makes "it just shows cached
/// numbers" impossible to diagnose.
private let log = Logger(subsystem: "dev.notchusage.app", category: "usage")

/// Single source of truth for the UI.
///
/// Aggregates subscription usage across providers, each with its own quirks:
///
/// - **Claude** — live from the usage endpoint, falling back to
///   `cachedUsageUtilization` in `~/.claude.json`. Ships its own `severity`.
///   Note that only the stock Claude Code TUI refreshes that cache, so for
///   anyone driving Claude Code another way the fallback is permanently stale
///   and the live path is what actually works.
/// - **ChatGPT** — read from Codex CLI's session logs, which embed OpenAI's
///   official `rate_limits` on nearly every turn. No endpoint call needed.
///
/// Providers that aren't installed simply don't appear.
@MainActor
final class UsageStore: ObservableObject {
    enum Status: Equatable {
        case loaded
        case configMissing
        case noUsageCache
    }

    enum Source: Equatable {
        case live
        case cache
    }

    // Claude specifics, kept for the headline rows.
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var status: Status = .configMissing
    @Published private(set) var source: Source = .cache
    @Published private(set) var liveError: String?

    /// Every provider we can see usage for.
    @Published private(set) var providers: [ProviderUsage] = []
    /// Per-model observed spend, used for the detail line under each provider.
    @Published private(set) var modelRows: [ModelRow] = []

    @Published private(set) var now: Date = .now

    /// Five minutes, not one. Sixty-second polling put ~1,400 requests a day
    /// on an undocumented endpoint and got this machine 429'd — which forced
    /// the stale-cache fallback and made the display worse than a slower poll
    /// ever would. Usage percentages don't move fast enough to justify the
    /// heat.
    static let pollInterval: Duration = .seconds(300)
    /// Consecutive 429s stretch the next sleep (2x, 4x, 8x — capped).
    private var rateLimitStrikes = 0

    private let url: URL
    private let decoder = UsageDecoder()
    private let client = UsageAPIClient()
    private let transcripts = TranscriptUsageReader()
    private var watcher: ClaudeConfigWatcher?
    private var tickTimer: Timer?
    private var pollTask: Task<Void, Never>?
    private var preferLive = false
    private var claudePlanType: String?
    /// Cached so the Keychain isn't hit on every poll. Reading a Keychain item
    /// is a privileged operation that crosses into `securityd`; doing it once a
    /// minute forever is wasteful when the token is valid for hours.
    private var cachedCredentials: ClaudeCredentials?

    init(url: URL = ClaudeConfigFile.defaultURL) {
        self.url = url
    }

    func start() {
        watcher = ClaudeConfigWatcher(url: url) { [weak self] in
            Task { @MainActor in self?.reloadFromCache() }
        }
        reloadFromCache()
        startPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        setCountdownActive(false)
    }

    /// The two providers the compact strip shows, in catalogue order.
    var primaryProvider: ProviderUsage? { providers.first }
    var secondaryProvider: ProviderUsage? { providers.dropFirst().first }

    // MARK: - Polling

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLive()
                await self?.refreshModels()
                await self?.rebuildProviders()
                let strikes = await self?.rateLimitStrikes ?? 0
                let multiplier = min(1 << strikes, 8)
                try? await Task.sleep(for: UsageStore.pollInterval * multiplier)
            }
        }
    }

    /// Returns cached credentials while they're comfortably valid, otherwise
    /// re-reads the Keychain. The 60s margin avoids racing an expiry between
    /// the check and the request.
    private func currentCredentials() throws -> ClaudeCredentials {
        if let cachedCredentials,
           !cachedCredentials.isExpired(now: Date().addingTimeInterval(60)) {
            return cachedCredentials
        }
        let fresh = try ClaudeCredentials.load()
        cachedCredentials = fresh
        return fresh
    }

    func refreshLive() async {
        do {
            let credentials = try currentCredentials()
            claudePlanType = credentials.subscriptionType
            let live = try await client.fetch(credentials: credentials, now: .now)
            snapshot = live
            status = .loaded
            source = .live
            preferLive = true
            liveError = nil
            rateLimitStrikes = 0
            now = .now
        } catch {
            // A rejected token is exactly the case where the cached copy is
            // stale, so drop it and re-read the Keychain next pass.
            if case UsageAPIClient.APIError.unauthorized = error {
                cachedCredentials = nil
            }
            if case UsageAPIClient.APIError.http(429) = error {
                rateLimitStrikes += 1
            }
            preferLive = false
            source = .cache
            liveError = Self.describe(error)
            log.notice("live usage unavailable: \(Self.describe(error), privacy: .public)")
            reloadFromCache()
        }
    }

    /// Assembles the provider list from every reader we have.
    func rebuildProviders() async {
        var result: [ProviderUsage] = []

        if let snapshot {
            result.append(
                .claude(
                    from: snapshot,
                    origin: source == .live ? .live : .logged,
                    planType: claudePlanType
                )
            )
        }

        // Reading Codex logs touches the filesystem; keep it off the main actor.
        // Parenthesised because a trailing closure directly inside `if let` is
        // ambiguous with the statement body.
        let codexTask = Task.detached(priority: .utility, operation: { CodexUsageReader.load() })
        if let codex = await codexTask.value {
            result.append(codex)
        }

        providers = result
    }

    /// Rebuilds observed per-model spend from local transcripts.
    ///
    /// The first pass scans ~7 days (~3s); later passes read only appended
    /// bytes, so they cost close to nothing.
    func refreshModels(now: Date = .now) async {
        let sevenDay = await transcripts.refresh(now: now)
        let fiveHour = await transcripts.burns(since: now.addingTimeInterval(-5 * 3_600))
        // Reads five small JSON files; still disk I/O, so keep it off the main
        // actor like the Codex read.
        let catalogue = await Task.detached(priority: .utility) { ModelCatalog.load() }.value

        modelRows = ModelRowBuilder.rows(
            catalogue: catalogue,
            burns5h: fiveHour,
            burns7d: sevenDay,
            snapshot: snapshot
        )
    }

    /// Heaviest model observed for a provider, for the detail line.
    func topModel(for provider: ModelProvider) -> ModelRow? {
        modelRows.first { $0.provider == provider && $0.hasActivity }
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case CredentialsError.notFound:
            return "Not signed in to Claude Code"
        case CredentialsError.expired:
            return "Token expired — run Claude Code to renew it"
        case CredentialsError.accessDenied:
            return "Keychain access denied"
        case CredentialsError.malformed:
            return "Unexpected credential format"
        case UsageAPIClient.APIError.unauthorized:
            return "Token rejected — run Claude Code to renew it"
        case UsageAPIClient.APIError.http(429):
            return "Rate limited by Anthropic — retrying more slowly"
        case UsageAPIClient.APIError.http(let code):
            return "Usage endpoint returned \(code)"
        case UsageAPIClient.APIError.transport(let detail):
            return "Network error: \(detail)"
        default:
            return "Live usage unavailable"
        }
    }

    // MARK: - Cache

    func reloadFromCache() {
        guard !preferLive else { return }

        guard ClaudeConfigFile.exists(at: url) else {
            snapshot = nil
            status = .configMissing
            return
        }

        do {
            let decoded = try decoder.decode(try ClaudeConfigFile.read(from: url))
            status = .loaded
            source = .cache
            if decoded != snapshot { snapshot = decoded }
        } catch UsageDecodingError.noUsageCache {
            snapshot = nil
            status = .noUsageCache
        } catch {
            // Almost certainly a mid-write read; keep the last good snapshot.
            // Logged at debug because it is expected and frequent.
            log.debug("config read failed, keeping last snapshot")
        }
    }

    // MARK: - Countdown ticking

    func setCountdownActive(_ active: Bool) {
        guard active else {
            tickTimer?.invalidate()
            tickTimer = nil
            return
        }
        guard tickTimer == nil else { return }

        now = .now
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = .now }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    // MARK: - Derived view state

    var age: DataAge? { snapshot.map { $0.age(now: now) } }
    var sessionWindow: LimitWindow? { snapshot?.sessionWindow }
    var weeklyWindow: LimitWindow? { snapshot?.weeklyWindow }

    /// Live data is fetched on demand, so only cached data needs the staleness
    /// treatment.
    var showsStalenessWarning: Bool {
        source == .cache && (age?.needsStalenessWarning ?? false)
    }
}
