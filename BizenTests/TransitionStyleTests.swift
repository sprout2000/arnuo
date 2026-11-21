import Foundation
import Testing
@testable import Bizen

/// 画像を切り替えるときのアニメーションの設定の読み方
///
/// テストはアプリの中で動くので、ふだんの設定（UserDefaults.standard）は使わない。
/// テストごとに使い捨ての保存場所を作り、終わったら消す
@Suite("Transition style")
struct TransitionStyleTests {
    let suiteName = "BizenTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    /// 使い捨ての保存場所を消す
    private func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("まだ選んでいなければ、クロスフェードになる")
    func defaultsToCrossfade() {
        defer { cleanUp() }
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
        #expect(TransitionStyle.defaultStyle == .crossfade)
    }

    @Test("選んで保存したアニメーションを、そのまま読む", arguments: TransitionStyle.allCases)
    func readsSavedStyle(style: TransitionStyle) {
        defer { cleanUp() }
        defaults.set(style.rawValue, forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == style)
    }

    @Test("前の版で「スライドする」をオンにしていたら、スライドとして引き継ぐ")
    func migratesLegacySlideSetting() {
        defer { cleanUp() }
        defaults.set(true, forKey: ViewerModel.slideTransitionKey)
        #expect(TransitionStyle.resolve(in: defaults) == .slide)
    }

    @Test("前の版で「スライドする」がオフなら、クロスフェードになる")
    func legacyOffBecomesCrossfade() {
        defer { cleanUp() }
        defaults.set(false, forKey: ViewerModel.slideTransitionKey)
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
    }

    @Test("新しい設定を選んでいれば、前の版の設定より優先する")
    func newSettingWinsOverLegacy() {
        defer { cleanUp() }
        defaults.set(true, forKey: ViewerModel.slideTransitionKey)
        defaults.set(TransitionStyle.none.rawValue, forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == TransitionStyle.none)
    }

    @Test("保存された値が知らないものなら、クロスフェードになる")
    func unknownValueFallsBack() {
        defer { cleanUp() }
        defaults.set("zoom", forKey: TransitionStyle.key)
        #expect(TransitionStyle.resolve(in: defaults) == .crossfade)
    }

    @Test("設定の保存名は変えない（変えると、選んだ設定が消えてしまう）")
    func keysAreStable() {
        #expect(TransitionStyle.key == "BizenTransitionStyle")
        #expect(ViewerModel.slideTransitionKey == "BizenSlideTransition")
        #expect(TransitionStyle.allCases.map(\.rawValue) == ["none", "slide", "crossfade"])
    }
}
