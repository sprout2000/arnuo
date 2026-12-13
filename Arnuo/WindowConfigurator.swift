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

    /// The saved window frame adjusted to the screen. Enlarged to the minimum size if smaller (keeping the top edge),
    /// shrunk to the screen if larger (e.g. after the screen got smaller with larger text), and moved onto the screen.
    /// If the screen is smaller than the minimum size, the minimum size is kept and the top left is aligned with the screen
    nonisolated static func fittedFrame(_ saved: NSRect, minSize: NSSize, in visible: NSRect) -> NSRect {
        var rect = saved
        // The size: at least the minimum, at most the screen (but never below the minimum)
        let width = max(minSize.width, min(rect.width, visible.width))
        let height = max(minSize.height, min(rect.height, visible.height))
        // Keep the top edge when the height changes
        rect.origin.y += rect.height - height
        rect.size = NSSize(width: width, height: height)
        // Move it onto the screen (the top left wins if it doesn't fit)
        if rect.maxX > visible.maxX { rect.origin.x = visible.maxX - rect.width }
        if rect.minX < visible.minX { rect.origin.x = visible.minX }
        if rect.minY < visible.minY { rect.origin.y = visible.minY }
        if rect.maxY > visible.maxY { rect.origin.y = visible.maxY - rect.height }
        return rect
    }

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
            // The close button asks first while editing, the same as Close (⌘W) in the File menu
            if let close = window.standardWindowButton(.closeButton) {
                close.target = self
                close.action = #selector(closeClicked)
            }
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

        @objc private func closeClicked(_ sender: Any?) {
            ViewerModel.shared.closeWindow(window)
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
            let savedFrame = NSRectFromString(saved)
            // Don't restore if it would be off screen (e.g. on a disconnected display).
            // Fit it to the screen it overlaps most
            guard let screen = NSScreen.screens.max(by: {
                $0.visibleFrame.intersection(savedFrame).area < $1.visibleFrame.intersection(savedFrame).area
            }), screen.visibleFrame.intersects(savedFrame) else { return }
            let minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: ContentView.minimumWindowSize)).size
            let rect = WindowConfigurator.fittedFrame(savedFrame, minSize: minSize, in: screen.visibleFrame)
            if window.frame != rect {
                window.setFrame(rect, display: true)
            }
        }
    }
}

private extension NSRect {
    /// The area (0 if empty)
    var area: CGFloat { isNull ? 0 : width * height }
}
