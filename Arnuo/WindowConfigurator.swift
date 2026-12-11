import AppKit
import SwiftUI

/// Saves and restores the window's position and size.
///
/// SwiftUI's Window scene applies defaultSize right after creating the window, so with NSWindow's
/// frame autosave alone, the restored frame is overwritten and the saved value is updated to that
/// size as well. So saving and restoring are done here, and nothing is saved until the restored
/// frame has settled.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObserverView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowObserverView: NSView {
        private static let key = "ArnuoWindowFrame"
        private var canSave = false
        /// Notification observers. nonisolated(unsafe) so they can be removed in deinit (outside the main actor)
        nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observers.isEmpty else { return }
            ViewerModel.shared.viewerWindow = window
            window.contentMinSize = ContentView.minimumWindowSize
            // Don't use macOS's window restoration (including full screen), so the app doesn't launch in full screen.
            // The position and size are remembered by saveFrame / restoreFrame below
            window.isRestorable = false
            // If it still opens in full screen, return to a normal window right away
            DispatchQueue.main.async { [weak window] in
                if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }

            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.willCloseNotification
            ]
            // Notifications arrive on the main queue (queue: .main), so state that this runs on the main actor, then save
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.saveFrame() }
                })
            }
            observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveFrame() }
            })

            // Restore after SwiftUI applies the initial size, and only then enable saving
            DispatchQueue.main.async { [weak self] in self?.restoreFrame() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.restoreFrame() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.canSave = true }
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        private func saveFrame() {
            guard canSave, let window, !window.styleMask.contains(.fullScreen) else { return }
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.key)
        }

        private func restoreFrame() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let saved = UserDefaults.standard.string(forKey: Self.key) else { return }
            var rect = NSRectFromString(saved)
            // Don't restore if it would be off screen (e.g. on a disconnected display)
            guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) else { return }
            // If the saved size is smaller than the minimum, enlarge it while keeping the top edge
            let minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: ContentView.minimumWindowSize)).size
            if rect.width < minSize.width { rect.size.width = minSize.width }
            if rect.height < minSize.height {
                rect.origin.y -= minSize.height - rect.height
                rect.size.height = minSize.height
            }
            if window.frame != rect {
                window.setFrame(rect, display: true)
            }
        }
    }
}
