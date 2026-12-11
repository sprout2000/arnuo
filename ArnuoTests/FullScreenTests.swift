import AppKit
import Testing
@testable import Arnuo

/// Presentation options in full screen (no Dock)
@Suite("Full Screen")
@MainActor
struct FullScreenTests {
    /// Whether AppKit accepts the combination (setting one it doesn't accept stops the app with an exception)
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

    /// Presentation options the system may use in full screen (test arguments are read outside the main actor, so it's nonisolated)
    private nonisolated static let systemOptions: [NSApplication.PresentationOptions] = [
        [.fullScreen, .autoHideMenuBar, .autoHideDock],
        [.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar],
        [.fullScreen, .hideMenuBar, .hideDock],
        [.fullScreen, .autoHideDock],
        [.fullScreen],
    ]

    @Test("Full screen hides the Dock. From any combination, the result is one AppKit accepts",
          arguments: systemOptions, [false, true])
    func hidesDock(options: NSApplication.PresentationOptions, autoHidesToolbar: Bool) {
        let result = ContentView.fullScreenPresentationOptions(from: options, autoHidesToolbar: autoHidesToolbar) ?? options
        #expect(result.contains(.hideDock))
        #expect(!result.contains(.autoHideDock))
        #expect(result.contains(.fullScreen))
        #expect(isValid(result))
    }

    @Test("On macOS 14, the top toolbar is hidden automatically too (except when the menu bar is set to always hide)")
    func autoHidesToolbar() {
        let result = ContentView.fullScreenPresentationOptions(from: [.fullScreen, .autoHideMenuBar, .autoHideDock],
                                                               autoHidesToolbar: true)
        #expect(result == [.fullScreen, .autoHideMenuBar, .hideDock, .autoHideToolbar])
    }

    @Test("Nothing changes outside full screen, or when the Dock is already hidden")
    func leavesOptionsAlone() {
        #expect(ContentView.fullScreenPresentationOptions(from: [], autoHidesToolbar: true) == nil)
        #expect(ContentView.fullScreenPresentationOptions(from: [.fullScreen, .autoHideMenuBar, .hideDock],
                                                          autoHidesToolbar: false) == nil)
    }

    @Test("After leaving full screen, all options hiding the Dock, the menu bar and the toolbar are removed")
    func restoresWindowedOptions() {
        let result = ContentView.windowedPresentationOptions(from: [.autoHideMenuBar, .hideDock, .autoHideToolbar])
        #expect(result.isEmpty)
        #expect(isValid(result))
    }
}
