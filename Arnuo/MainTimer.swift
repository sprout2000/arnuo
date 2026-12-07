import Foundation

/// メインスレッドの RunLoop で動くタイマーを作る（追加はそれぞれの呼び出し側で行う）。
/// Timer のブロックは、どのスレッドで呼ばれるか型の上ではわからないので、Swift 6 ではメインアクターの
/// 値に触れない。メインの RunLoop に追加したタイマーはメインスレッドで動くので、
/// MainActor.assumeIsolated で「メインアクターの上で動いている」と示してから中の処理を呼ぶ
@MainActor
func makeMainTimer(interval: TimeInterval, repeats: Bool,
                   _ body: @escaping @MainActor (Timer) -> Void) -> Timer {
    // Swift 6 では、メインアクターの関数（body）はそのまま Timer のブロック（@Sendable）に持ち込める
    Timer(timeInterval: interval, repeats: repeats) { timer in
        nonisolated(unsafe) let timer = timer
        MainActor.assumeIsolated { body(timer) }
    }
}
