import ClaudeUsageCore
import Foundation

// Developer tool. Prints exactly what the notch would display, so live-data
// problems can be diagnosed without launching a GUI.
//
//   usage-probe                 try live, fall back to the cached config
//   usage-probe --providers     every provider's subscription usage
//   usage-probe --models        per-model token burn from local transcripts
//   usage-probe --cache-only    never touch the network or the Keychain
//   usage-probe --raw-account   include the account UUID (omitted by default)
//
// Keychain reads here are non-interactive. This is a separate binary from the
// app with its own code identity, so it would otherwise raise a GUI access
// prompt that a command-line tool has no way to answer, and simply hang.

let arguments = CommandLine.arguments
let cacheOnly = arguments.contains("--cache-only")
let showAccount = arguments.contains("--raw-account")
let now = Date()

func render(_ snapshot: UsageSnapshot, source: String) {
    print("Claude usage — \(source)")
    print(String(repeating: "─", count: 46))
    if showAccount {
        print("account   \(snapshot.accountUUID ?? "n/a")")
    }
    print("fetched   \(snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened))")

    let age = snapshot.age(now: now)
    print("age       \(RelativeAge.describe(age.seconds))\(age.needsStalenessWarning ? "  ⚠ STALE" : "")")
    print("")

    if snapshot.windows.isEmpty { print("No limit windows present.") }

    for window in snapshot.orderedWindows {
        let expired = window.hasExpired(now: now)
        let countdown = window.timeUntilReset(now: now).flatMap(ResetCountdown.format) ?? "—"
        let marker =
            switch window.displaySeverity(now: now) {
            case .critical: "●"
            case .warning: "◐"
            case .normal: "○"
            }

        var line = "\(marker) \(window.shortLabel.padding(toLength: 10, withPad: " ", startingAt: 0))"
        if let remaining = window.remainingPercent(now: now) {
            line += String(format: "%3d%% left", remaining)
        } else {
            line += "  — left"
        }
        line += "  resets in \(countdown)"
        if expired { line += "   (window reset — value is stale)" }
        print(line)
    }

    if let extra = snapshot.extraUsage, extra.isEnabled {
        print("")
        print(String(
            format: "extra usage  %d%%  (%.2f / %.2f %@)",
            extra.percent, extra.usedMajorUnits, extra.limitMajorUnits, extra.currency
        ))
    }
}

func renderCache() {
    guard ClaudeConfigFile.exists() else {
        print("Claude Code config not found at \(ClaudeConfigFile.defaultURL.path)")
        exit(1)
    }
    do {
        render(try UsageDecoder().decode(try ClaudeConfigFile.read()), source: "cached ~/.claude.json")
    } catch UsageDecodingError.noUsageCache {
        print("Config found, but Claude Code has never populated the usage cache.")
        exit(2)
    } catch {
        print("Config is not valid JSON (possibly a torn read — try again).")
        exit(3)
    }
}

func renderModels() async {
    let started = Date()
    let reader = TranscriptUsageReader()
    let sevenDay = await reader.refresh(now: now)
    let fiveHour = await reader.burns(since: now.addingTimeInterval(-5 * 3600))
    let elapsed = Date().timeIntervalSince(started)

    let catalogue = ModelCatalog.load()
    let names = Dictionary(catalogue.map { ($0.slug, $0.name) }, uniquingKeysWith: { a, _ in a })

    print("\nper-model burn (local transcripts, weighted tokens)")
    print(String(repeating: "─", count: 46))
    print(String(format: "  scanned in %.2fs, %d events retained", elapsed, await reader.eventCount))
    print("")

    let fiveHourBySlug = Dictionary(fiveHour.map { ($0.model, $0) }, uniquingKeysWith: { a, _ in a })
    for burn in sevenDay.prefix(8) {
        let label = names[burn.model] ?? burn.model
        let provider = ModelProvider.infer(fromSlug: burn.model).displayName
        let recent = fiveHourBySlug[burn.model].map { TokenFormat.short($0.tokens.weighted) } ?? "—"
        print("  \(label.padding(toLength: 22, withPad: " ", startingAt: 0)) \(provider.padding(toLength: 8, withPad: " ", startingAt: 0)) 5h \(recent.padding(toLength: 7, withPad: " ", startingAt: 0)) 7d \(TokenFormat.short(burn.tokens.weighted))")
    }

    let usable = catalogue.filter(\.isUsable)
    print("\navailable models: \(usable.count) of \(catalogue.count) catalogued")
    for provider in ModelProvider.allCases {
        let group = usable.filter { $0.provider == provider }
        if !group.isEmpty {
            print("  \(provider.displayName): \(group.map(\.name).prefix(4).joined(separator: ", "))")
        }
    }
}

func renderProviders() async {
    print("provider subscription usage")
    print(String(repeating: "─", count: 52))

    var all: [ProviderUsage] = []

    // Claude — live endpoint, falling back to the cached config.
    if let credentials = try? ClaudeCredentials.load(now: now, allowInteraction: false),
       let snapshot = try? await UsageAPIClient().fetch(credentials: credentials, now: now) {
        all.append(.claude(from: snapshot, origin: .live, planType: credentials.subscriptionType))
    } else if let data = try? ClaudeConfigFile.read(),
              let snapshot = try? UsageDecoder().decode(data) {
        all.append(.claude(from: snapshot, origin: .logged, planType: nil))
    }

    // ChatGPT / Codex — from Codex CLI session logs.
    if let codex = CodexUsageReader.load(now: now) { all.append(codex) }

    if all.isEmpty { print("  no provider usage found") }

    for usage in all {
        let age = usage.age(now: now)
        let origin = usage.origin == .live ? "live" : "logged"
        print("\n\(usage.provider.displayName)  [\(origin)] plan=\(usage.planType ?? "?")  \(RelativeAge.describe(age.seconds))\(age.needsStalenessWarning ? "  ⚠" : "")")
        for window in usage.orderedWindows {
            let expired = window.hasExpired(now: now)
            let countdown = window.timeUntilReset(now: now).flatMap(ResetCountdown.format) ?? "—"
            let remaining = window.remainingPercent(now: now).map { "\($0)%" } ?? "—"
            print(String(
                format: "   %-12s %4s left  resets in %@%@",
                (window.shortLabel as NSString).utf8String!,
                (remaining as NSString).utf8String!,
                countdown,
                expired ? "  (awaiting fresh data)" : ""
            ))
        }
        if let balance = usage.creditBalance { print("   credits      \(balance)") }
    }
}

if arguments.contains("--providers") {
    await renderProviders()
    exit(0)
}

if arguments.contains("--models") {
    await renderModels()
    exit(0)
}

if cacheOnly {
    renderCache()
} else {
    do {
        let credentials = try ClaudeCredentials.load(now: now, allowInteraction: false)
        let snapshot = try await UsageAPIClient().fetch(credentials: credentials, now: now)
        render(snapshot, source: "live endpoint")
        if let tier = credentials.subscriptionType {
            print("\nplan      \(tier)")
        }
    } catch {
        print("Live fetch failed: \(error)")
        print("Falling back to cache.\n")
        renderCache()
    }
}
