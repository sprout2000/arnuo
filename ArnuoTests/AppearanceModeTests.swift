import AppKit
import Foundation
import Testing
@testable import Arnuo

/// ダークモード・ライトモードの設定
@Suite("Appearance mode")
struct AppearanceModeTests {
    /// テスト用の、ほかと混ざらない設定の置き場所
    private func makeDefaults() throws -> UserDefaults {
        let name = "ArnuoTests.Appearance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("まだ選んでいないときは、システムの設定に従う")
    func defaultFollowsSystem() throws {
        let defaults = try makeDefaults()
        #expect(AppearanceMode.resolve(in: defaults) == .system)
        #expect(AppearanceMode.system.appearanceName == nil)
    }

    @Test("選んだモードを覚えている（前の版で選んだダーク・ライトもそのまま）",
          arguments: [AppearanceMode.system, .dark, .light])
    func remembersChoice(mode: AppearanceMode) throws {
        let defaults = try makeDefaults()
        defaults.set(mode.rawValue, forKey: AppearanceMode.key)
        #expect(AppearanceMode.resolve(in: defaults) == mode)
    }

    @Test("知らない値が入っていたら、システムの設定に従う")
    func unknownValueFallsBackToSystem() throws {
        let defaults = try makeDefaults()
        defaults.set("sepia", forKey: AppearanceMode.key)
        #expect(AppearanceMode.resolve(in: defaults) == .system)
    }

    @Test("ダークとライトは、それぞれの見た目に固定する")
    func fixedAppearances() {
        #expect(AppearanceMode.dark.appearanceName == .darkAqua)
        #expect(AppearanceMode.light.appearanceName == .aqua)
    }
}
