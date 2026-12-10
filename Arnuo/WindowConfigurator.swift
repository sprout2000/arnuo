import AppKit
import SwiftUI

/// ウィンドウの位置とサイズを記憶・復元する
///
/// SwiftUI の Window シーンは生成直後に defaultSize を適用するため、
/// NSWindow の frame autosave だけだと復元した値が上書きされ、
/// 保存値までそのサイズに更新されてしまう。そこで保存と復元を自前で行い、
/// 復元が落ち着くまでは保存しない。
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObserverView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowObserverView: NSView {
        private static let key = "ArnuoWindowFrame"
        private var canSave = false
        /// 通知の登録。deinit（メインアクターの外）から外せるよう nonisolated(unsafe) にしている
        nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
        /// ウィンドウを閉じる前に尋ねるための delegate（ウィンドウは delegate を強く持たないので、ここで持つ）
        private var closeGuard: WindowCloseGuard?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observers.isEmpty else { return }
            ViewerModel.shared.viewerWindow = window
            window.contentMinSize = ContentView.minimumWindowSize
            // フルスクリーンのまま起動しないよう、macOS によるウィンドウの状態の復元（フルスクリーンを含む）を使わない。
            // 位置とサイズは、下の saveFrame / restoreFrame で自前で覚えている
            window.isRestorable = false
            // それでもフルスクリーンで開いた場合は、すぐに通常のウィンドウに戻す
            DispatchQueue.main.async { [weak window] in
                if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }

            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.willCloseNotification
            ]
            // 通知はメインキュー（queue: .main）で届くので、メインアクターの上で動いていると示してから保存する
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.saveFrame() }
                })
            }
            observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveFrame() }
            })

            // 閉じる前に、編集中の変更を破棄してよいかを尋ねる。SwiftUI が delegate を設定したあとに差し込む
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, !(window.delegate is WindowCloseGuard) else { return }
                let closeGuard = WindowCloseGuard(original: window.delegate)
                self.closeGuard = closeGuard
                window.delegate = closeGuard
            }

            // SwiftUI の初期サイズ適用より後に復元し、その後で保存を有効にする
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
            // 外したモニターなどで画面外になった場合は復元しない
            guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) else { return }
            // 以前の保存値が最小サイズより小さい場合は、上端を保ったまま引き上げる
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

    /// ウィンドウを閉じる前（閉じるボタン・⌘W）に、編集中の変更を破棄してよいかを尋ねる delegate。
    /// SwiftUI が設定した元の delegate を包み、ほかの知らせはすべて元の delegate に渡す
    @MainActor
    private final class WindowCloseGuard: NSObject, NSWindowDelegate {
        /// 元の delegate。responds(to:) などはメインアクターの外から呼ばれうるので、変えない値として持つ
        nonisolated(unsafe) private let original: (any NSWindowDelegate)?

        init(original: (any NSWindowDelegate)?) {
            self.original = original
            super.init()
        }

        nonisolated override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
        }

        nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let original, original.responds(to: aSelector) { return original }
            return super.forwardingTarget(for: aSelector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard ViewerModel.shared.confirmClosingWindow(sender) else { return false }
            return original?.windowShouldClose?(sender) ?? true
        }
    }
}
