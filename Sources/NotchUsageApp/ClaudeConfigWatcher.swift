import Dispatch
import Foundation

/// Watches `~/.claude.json` and reports that it may have changed.
///
/// Two details matter more than they look:
///
/// 1. **Debouncing.** The file is ~171KB and Claude Code rewrites it constantly
///    for unrelated keys (announcement impressions, experiment caches…). Without
///    coalescing, this fires dozens of times an hour and re-renders the notch
///    for nothing. The store additionally diffs the decoded snapshot, so a write
///    that did not touch usage produces no UI work at all.
///
/// 2. **Atomic replacement.** Editors and config writers typically write to a
///    temp file and `rename(2)` it into place. That leaves the original inode —
///    and therefore our file descriptor — orphaned, so the watch goes silent
///    forever while appearing healthy. On `.delete`/`.rename` we tear down and
///    re-establish the watch against the new inode.
///
/// `@unchecked Sendable` is a deliberate claim, not a silencer: every mutable
/// property (`source`, `descriptor`, `debounceItem`, `retryItem`) is touched
/// only from the private serial `queue`. The exception is `deinit`, which calls
/// `cancel()` on the source and work items — all documented as thread-safe.
final class ClaudeConfigWatcher: @unchecked Sendable {
    private let url: URL
    private let debounceInterval: TimeInterval
    private let onChange: @Sendable () -> Void

    private let queue = DispatchQueue(label: "dev.notchusage.config-watcher")
    private var source: DispatchSourceFileSystemObject?
    private var descriptor: CInt = -1
    private var debounceItem: DispatchWorkItem?
    private var retryItem: DispatchWorkItem?

    init(
        url: URL,
        debounceInterval: TimeInterval = 0.25,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.url = url
        self.debounceInterval = debounceInterval
        self.onChange = onChange
        queue.async { [weak self] in self?.start() }
    }

    deinit {
        source?.cancel()
        debounceItem?.cancel()
        retryItem?.cancel()
    }

    // MARK: - Watch lifecycle

    private func start() {
        teardown()

        descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // The file may not exist yet (Claude Code never run). Poll gently
            // until it appears rather than giving up permanently.
            scheduleRetry()
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .delete, .rename, .link],
            queue: queue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let events = source.data

            if events.contains(.delete) || events.contains(.rename) {
                // Atomically replaced: our descriptor now points at a dead
                // inode. Re-arm against the new file, then report the change.
                self.start()
                self.scheduleNotification()
                return
            }
            self.scheduleNotification()
        }

        source.setCancelHandler { [descriptor = self.descriptor] in
            if descriptor >= 0 { close(descriptor) }
        }

        self.source = source
        source.resume()

        // Report once on establishment so callers get an initial value.
        scheduleNotification()
    }

    private func teardown() {
        source?.cancel()  // cancel handler closes the descriptor
        source = nil
        descriptor = -1
        retryItem?.cancel()
        retryItem = nil
    }

    private func scheduleRetry() {
        let item = DispatchWorkItem { [weak self] in self?.start() }
        retryItem = item
        queue.asyncAfter(deadline: .now() + 5, execute: item)
    }

    /// Coalesces a burst of writes into a single notification.
    private func scheduleNotification() {
        debounceItem?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        debounceItem = item
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }
}
