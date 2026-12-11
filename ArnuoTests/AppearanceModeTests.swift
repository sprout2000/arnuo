import AppKit
import Foundation
import Testing
@testable import Arnuo

/// The dark and light mode setting
@Suite("Appearance mode")
struct AppearanceModeTests {
    /// A place for settings used only by the test, kept apart from others
    private func makeDefaults() throws -> UserDefaults {
        let name = "ArnuoTests.Appearance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("Follows the system setting when nothing has been chosen")
    func defaultFollowsSystem() throws {
        let defaults = try makeDefaults()
        #expect(AppearanceMode.resolve(in: defaults) == .system)
        #expect(AppearanceMode.system.appearanceName == nil)
    }

    @Test("Remembers the chosen mode (including dark or light chosen in an older version)",
          arguments: [AppearanceMode.system, .dark, .light])
    func remembersChoice(mode: AppearanceMode) throws {
        let defaults = try makeDefaults()
        defaults.set(mode.rawValue, forKey: AppearanceMode.key)
        #expect(AppearanceMode.resolve(in: defaults) == mode)
    }

    @Test("Follows the system setting if an unknown value is stored")
    func unknownValueFallsBackToSystem() throws {
        let defaults = try makeDefaults()
        defaults.set("sepia", forKey: AppearanceMode.key)
        #expect(AppearanceMode.resolve(in: defaults) == .system)
    }

    @Test("Dark and light each fix the appearance")
    func fixedAppearances() {
        #expect(AppearanceMode.dark.appearanceName == .darkAqua)
        #expect(AppearanceMode.light.appearanceName == .aqua)
    }
}
