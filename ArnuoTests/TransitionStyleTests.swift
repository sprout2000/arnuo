import Foundation
import Testing
@testable import Arnuo

/// Reading the setting for the animation when switching images
///
/// Tests run inside the app, so the real settings (UserDefaults.standard) aren't used.
/// Each test makes throwaway defaults and removes them afterward
@Suite("Transition style")
struct TransitionStyleTests {
    let suiteName = "ArnuoTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    /// Removes the throwaway defaults
    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("Crossfade when nothing has been chosen")
    func defaultsToCrossfade() {
        defer { cleanUp() }
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
        #expect(TransitionStyle.defaultStyle == .crossfade)
    }

    @Test("Reads the chosen and saved animation as is", arguments: TransitionStyle.allCases)
    func readsSavedStyle(style: TransitionStyle) {
        defer { cleanUp() }
        defaults.set(style.rawValue, forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == style)
    }

    @Test("If Slide was on in the older version, it carries over as Slide")
    func migratesLegacySlideSetting() {
        defer { cleanUp() }
        defaults.set(true, forKey: ViewerModel.slideTransitionKey)
        #expect(TransitionStyle.resolve(in: defaults) == .slide)
    }

    @Test("If Slide was off in the older version, it's Crossfade")
    func legacyOffBecomesCrossfade() {
        defer { cleanUp() }
        defaults.set(false, forKey: ViewerModel.slideTransitionKey)
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
    }

    @Test("A newly chosen setting takes precedence over the older version's")
    func newSettingWinsOverLegacy() {
        defer { cleanUp() }
        defaults.set(true, forKey: ViewerModel.slideTransitionKey)
        defaults.set(TransitionStyle.none.rawValue, forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == TransitionStyle.none)
    }

    @Test("Crossfade if the saved value is unknown")
    func unknownValueFallsBack() {
        defer { cleanUp() }
        defaults.set("zoom", forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
    }

    @Test("The settings key doesn't change (changing it would lose the chosen setting)")
    func keysAreStable() {
        #expect(TransitionStyle.key == "ArnuoTransitionStyle")
        #expect(ViewerModel.slideTransitionKey == "ArnuoSlideTransition")
        #expect(TransitionStyle.allCases.map(\.rawValue) == ["none", "slide", "crossfade"])
    }
}
