import AppKit
import ClaudeUsageCore
import Combine
import DynamicNotchKit
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private var notch: DynamicNotch<ExpandedView, CompactLeadingView, CompactTrailingView>?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.start()
        // The compact strip shows a percentage but no countdown, so the
        // once-a-minute clock only runs while the panel is expanded.
        store.setCountdownActive(false)

        let store = self.store
        let notch = DynamicNotch(
            hoverBehavior: .all,
            // .auto renders a real notch where the hardware has one and a
            // floating pill everywhere else — Mac minis, Studios, external
            // displays and pre-2021 laptops all get the same interface.
            style: .auto,
            expanded: { ExpandedView(store: store) },
            compactLeading: { CompactLeadingView(store: store) },
            compactTrailing: { CompactTrailingView(store: store) }
        )
        self.notch = notch

        // Hover expands. DynamicNotchHoverBehavior only governs visibility,
        // haptics and shadow, so the compact↔expanded transition is ours.
        notch.$isHovering
            .removeDuplicates()
            .sink { [weak self] hovering in
                Task { @MainActor in
                    guard let self, let notch = self.notch else { return }
                    self.store.setCountdownActive(hovering)
                    if hovering {
                        await notch.expand()
                    } else {
                        await notch.compact()
                    }
                }
            }
            .store(in: &cancellables)

        Task { await notch.compact() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
    }
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
// Accessory: no Dock icon, no menu bar item, never steals ⌘-Tab focus.
// The .app bundle sets LSUIElement too; this covers running the raw binary.
app.setActivationPolicy(.accessory)
app.run()
