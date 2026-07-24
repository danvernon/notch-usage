import AppKit
import ClaudeUsageCore
import SwiftUI

struct ExpandedView: View {
    @ObservedObject var store: UsageStore
    /// Two-step confirm for quitting.
    ///
    /// The baseline calls for a dialog on destructive actions, and quitting
    /// qualifies: this is an accessory app, so once it's gone there is no Dock
    /// icon or menu bar item to bring it back — you need Finder or a terminal.
    /// A modal alert would fight a panel that dismisses on mouse-out, so the
    /// native equivalent here is an inline arm-then-confirm.
    @State private var confirmingQuit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if store.providers.isEmpty {
                emptyState
            } else {
                ProvidersSection(store: store)

                if let extra = store.snapshot?.extraUsage, extra.isEnabled {
                    Divider().opacity(0.2)
                    ExtraUsageRow(extra: extra)
                }
            }

            if let liveError = store.liveError {
                Divider().opacity(0.2)
                Label(liveError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 16)
        // Asymmetric: DynamicNotchKit already reserves clearance above for the
        // notch cutout, so a symmetric top pad stacks on top of it and leaves a
        // dead band. Keep the top tight and let the bottom breathe.
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(width: 400)
    }

    private var header: some View {
        HStack {
            Text("Usage")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button {
                if confirmingQuit {
                    NSApplication.shared.terminate(nil)
                } else {
                    confirmingQuit = true
                }
            } label: {
                if confirmingQuit {
                    Text("Quit?")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.red.opacity(0.15), in: Capsule())
                } else {
                    Image(systemName: "power")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help(confirmingQuit ? "Click again to quit" : "Quit Notch Usage")
            .accessibilityLabel(confirmingQuit ? "Confirm quit" : "Quit Notch Usage")
            // Disarm when the panel closes, so a stray click next time you
            // hover doesn't quit an app you only meant to glance at.
            .onDisappear { confirmingQuit = false }
        }
    }

    /// Every empty state offers exactly one next action, per the UI baseline —
    /// a state that only describes a problem leaves you stuck in it.
    @ViewBuilder
    private var emptyState: some View {
        switch store.status {
        case .configMissing:
            EmptyStateView(
                title: "No providers detected",
                detail: "Install Claude Code or Codex, then run a session.",
                actionTitle: "Open Claude Code site",
                action: { NSWorkspace.shared.open(URL(string: "https://claude.com/claude-code")!) }
            )
        case .noUsageCache:
            EmptyStateView(
                title: "No usage data yet",
                detail: "Run a session once and your limits appear here.",
                actionTitle: "Check again",
                action: { Task { await store.refreshLive(); await store.rebuildProviders() } }
            )
        case .loaded:
            // Structural placeholder rather than a spinner: the panel keeps its
            // shape, so it doesn't jump when the real rows arrive.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<2, id: \.self) { _ in SkeletonCard() }
            }
        }
    }
}

private struct ExtraUsageRow: View {
    let extra: ExtraUsage

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Extra usage credits")
                .font(.system(size: 11, weight: .medium))
            Spacer()
            Text(
                String(
                    format: "%.2f / %.2f %@",
                    extra.usedMajorUnits, extra.limitMajorUnits, extra.currency
                )
            )
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

private struct EmptyStateView: View {
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium))
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(actionTitle, action: action)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ProviderBrand.color(for: .claude))
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Structural skeleton matching a provider card's layout.
private struct SkeletonCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5).frame(width: 18, height: 18)
                RoundedRectangle(cornerRadius: 3).frame(width: 70, height: 11)
                Spacer()
            }
            RoundedRectangle(cornerRadius: 2).frame(height: 4)
            RoundedRectangle(cornerRadius: 2).frame(height: 4)
        }
        .foregroundStyle(.white.opacity(0.07))
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.02)))
    }
}
