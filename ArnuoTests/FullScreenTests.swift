import AppKit
import Testing
@testable import Arnuo

/// フルスクリーンの表示オプション（Dock を出さない）
@Suite("Full Screen")
@MainActor
struct FullScreenTests {
    /// AppKit が受け付ける組み合わせか（受け付けない組み合わせを設定すると、アプリが例外で止まる）
    private func isValid(_ options: NSApplication.PresentationOptions) -> Bool {
        if options.contains(.autoHideDock), options.contains(.hideDock) { return false }
        if options.contains(.autoHideMenuBar), options.contains(.hideMenuBar) { return false }
        if options.contains(.hideMenuBar), !options.contains(.hideDock) { return false }
        if options.contains(.autoHideMenuBar), !options.contains(.hideDock), !options.contains(.autoHideDock) {
            return false
        }
        if options.contains(.autoHideToolbar),
           !options.contains(.fullScreen) || !options.contains(.autoHideMenuBar) { return false }
        return true
    }

    /// システムがフルスクリーンで使いうる表示オプション（テストの引数はメインアクターの外で読まれるので、nonisolated にする）
    private nonisolated static let systemOptions: [NSApplication.PresentationOptions] = [
        [.fullScreen, .autoHideMenuBar, .autoHideDock],
        [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar],
        [.fullScreen, .hideMenuBar, .hideDock],
        [.fullScreen, .autoHideDock],
        [.fullScreen],
    ]

    @Test("フルスクリーンでは Dock を出さない。どの組み合わせから変えても、AppKit が受け付ける組み合わせになる",
          arguments: systemOptions, [false, true])
    func hidesDock(options: NSApplication.PresentationOptions, autoHidesToolbar: Bool) {
        let result = ContentView.fullScreenPresentationOptions(from: options, autoHidesToolbar: autoHidesToolbar) ?? options
        #expect(result.contains(.hideDock))
        #expect(!result.contains(.autoHideDock))
        #expect(result.contains(.fullScreen))
        #expect(isValid(result))
    }

    @Test("macOS 14 では、上部のツールバーも自動で隠す（メニューバーを常に隠す設定のときを除く）")
    func autoHidesToolbar() {
        let result = ContentView.fullScreenPresentationOptions(from: [.fullScreen, .autoHideMenuBar, .autoHideDock],
                                                               autoHidesToolbar: true)
        #expect(result == [.fullScreen, .autoHideMenuBar, .hideDock, .autoHideToolbar])
    }

    @Test("フルスクリーンでないときと、もう Dock を出さない設定のときは、変えない")
    func leavesOptionsAlone() {
        #expect(ContentView.fullScreenPresentationOptions(from: [], autoHidesToolbar: true) == nil)
        #expect(ContentView.fullScreenPresentationOptions(from: [.fullScreen, .autoHideMenuBar, .hideDock],
                                                          autoHidesToolbar: false) == nil)
    }

    @Test("フルスクリーンを終えたら、Dock・メニューバー・ツールバーを隠す指定をすべて外す")
    func restoresWindowedOptions() {
        let result = ContentView.windowedPresentationOptions(from: [.autoHideMenuBar, .hideDock, .autoHideToolbar])
        #expect(result.isEmpty)
        #expect(isValid(result))
    }
}
