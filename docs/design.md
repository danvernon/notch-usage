# Notch Usage — Design

Status: implemented (v0.1.1)

## Problem

Claude Code and Codex both report subscription usage, but only inside a terminal
session. There's no ambient way to see how close you are to a limit while
working, so hitting one arrives without warning mid-task.

## Goal

Put official usage percentages for every AI subscription in the MacBook notch,
with a countdown to each reset.

## Data sources

Four candidates were measured on a real machine before choosing.

| Source | Contents | Verdict |
|---|---|---|
| `~/.claude/projects/**/*.jsonl` | Per-message `usage` and `model` | Kept, but only for per-model token burn. Carries no limit percentages. |
| `~/.claude/stats-cache.json` | Aggregated `modelUsage` with `costUSD` | Rejected. A cache, observed months stale. |
| `~/.claude.json` → `cachedUsageUtilization` | The official `/usage` payload | Kept as fallback. See below. |
| `api.anthropic.com/api/oauth/usage` | The same payload, live | **Primary source for Claude.** |
| `~/.codex/**/rollout-*.jsonl` → `rate_limits` | OpenAI's official `used_percent` | **Primary source for Codex.** |

### Why the cache alone failed

`cachedUsageUtilization` is refreshed only by the stock interactive Claude Code
TUI. Any other client writes the file without updating its usage block.

Measured on the development machine: a config with an mtime of *one minute ago*
carried usage figures fetched **2.5 days earlier**, describing a 5-hour window
that had expired two days before. A naive reader would have displayed a
confident red 93%.

The live endpoint was found by searching the CLI binary for `/api/oauth/usage`
and verified against a real account. It needs the `anthropic-beta:
oauth-2025-04-20` header and the OAuth token from the `Claude Code-credentials`
Keychain item.

**Trade-off accepted:** the app now makes a network request and reads a
credential, which the cache-only design did not. In exchange the figures are
correct. The endpoint is undocumented and may breach Anthropic's terms; every
failure path degrades to the cache.

### Codex

Codex CLI writes a `token_count` event carrying `rate_limits` on nearly every
turn, with `used_percent`, `window_minutes`, `resets_at` and `plan_type`. No API
call is needed. The last 512KB of each recently-touched rollout file is scanned
backwards, and the most *conservative* reading wins: concurrent Codex sessions
were observed disagreeing by ~100 percentage points within minutes, and showing
the optimistic one means claiming allowance a parallel session already spent.

## Architecture

```
Sources/
├─ ClaudeUsageCore/     pure Swift, no AppKit
│   ├─ UsageSnapshot        Claude's decoded payload
│   ├─ LimitWindow          kind/group/percent/severity/resetsAt/isActive
│   ├─ ProviderUsage        vendor-agnostic wrapper around LimitWindow
│   ├─ UsageDecoder         Data → UsageSnapshot (cached and live forms)
│   ├─ UsageAPIClient       the live endpoint
│   ├─ ClaudeCredentials    Keychain read
│   ├─ CodexUsageReader     ChatGPT limits from Codex logs
│   ├─ TranscriptUsageReader  incremental per-model token burn
│   ├─ ModelCatalog         which models are reachable
│   ├─ DataAge / ResetCountdown
│   └─ ClaudeConfigFile     the fallback read
├─ NotchUsageApp/       window, polling, views
└─ UsageProbe/          CLI diagnostics
```

### Data flow

```
 ┌─ api.anthropic.com ──────┐
 ├─ ~/.claude.json (fallback)├──▶ UsageStore ──▶ DynamicNotch ─┬─ compact
 ├─ ~/.codex/rollout-*.jsonl┤   (@Published)                   └─ expanded
 └─ ~/.claude/projects/*.jsonl┘
```

Two independent clocks: a 60-second poll changes values, and a separate
60-second timer changes only countdown labels and is suspended while collapsed.
Conflating them would re-read a 171MB corpus to render a label with minute
granularity.

### Key decisions

1. **`ProviderUsage` reuses `LimitWindow`.** Expiry suppression, severity
   colouring and countdown formatting behave identically across vendors. Adding
   a provider means writing a reader.

2. **Decode `limits[]` generically.** Unknown `kind` values are humanised rather
   than dropped; unknown `severity` values degrade to `normal` rather than
   failing the decode.

3. **Expiry overrides severity.** `displaySeverity(now:)` returns `.normal` once
   `resets_at` has passed. The raw value is preserved; only display is
   suppressed. This is the app's central correctness guarantee.

4. **Numbers decode leniently.** The live endpoint sends `utilization: 19.0`
   where the cache sends `93`. A strict `Int` decode threw on live data.

5. **Brand colour for figures, always.** Each provider's rows read in its own
   colour so vendors are distinguishable at a glance. An earlier red-at-critical
   override was removed: brand colours vary in how alarming they look, so red
   signalled urgency on a different scale per provider. Percentages show
   *remaining* allowance, inverted at display from the wire format's "used".

6. **Names, not logos.** Providers are identified by their service name in
   their brand colour. Hand-drawn marks looked almost-right, and bundling real
   artwork puts vendor trademarks in an MIT repo; a word is also more legible
   than any mark at 13px.

7. **Synthetic notch everywhere.** `DynamicNotchStyle.auto` renders a real notch
   where hardware provides one and a floating pill otherwise.

8. **Sign with a real certificate.** Keychain ACLs bind to code identity; an
   ad-hoc signature has none, so the grant is forgotten on every rebuild.

## Error states

| Condition | Behaviour |
|---|---|
| Live fetch fails | Fall back to cache, label the reason |
| Token expired or rejected | "run Claude Code to renew it" |
| Keychain denied | Explicit message, cache still shown |
| `~/.claude.json` missing | Empty state with a next action |
| Malformed JSON (mid-write) | Keep last good snapshot |
| `fetchedAtMs` old | Dim to 45%, show "2d ago" |
| `resets_at` past | Show 0%, "reset", suppress severity colour |
| Null plan-gated buckets | Skipped silently |
| Clock skew / future timestamp | Treated as fresh, age clamped to 0 |
| Codex not installed | Provider omitted entirely |

## Testing

`ClaudeUsageCore` takes injected `Date` values throughout, so freshness, expiry
and countdowns are deterministic. 62 tests across 15 suites cover both decoders,
the legacy fallback, lenient ISO8601 parsing (Anthropic uses 6-digit fractional
seconds), Codex rate-limit parsing including truncated tails, transcript
aggregation, and every row of the table above.

Fixtures: Pro, Max, live-endpoint, legacy-only, missing-cache, truncated. All
scrubbed of account identifiers.

## Known limitations

- The Claude endpoint is undocumented and may change or stop working.
- Codex figures are only as fresh as your last Codex turn.
- Token refresh isn't implemented; an expired token requires running Claude Code.
- Cursor and Grok are recognised but expose no usage data.
