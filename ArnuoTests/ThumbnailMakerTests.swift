import CoreGraphics
import Foundation
import Testing
@testable import Arnuo

/// 編集画面の見本を作る段取り（作っている途中の頼みをまとめる・内容が同じなら作り直さない）
@MainActor
@Suite("Thumbnail maker")
struct ThumbnailMakerTests {
    /// 裏のスレッドで、見本を描いた回数を数える
    final class RenderCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    /// 見本のもとにする設定（テストの途中で変える）と、できた見本を受け取った回数
    final class State {
        var settings = EditSettings()
        var published: [[Int: CGImage]] = []
    }

    let state: State
    let counter: RenderCounter
    let maker: ThumbnailMaker<Int>

    init() throws {
        let source = SendableImage(cgImage: try TestImage.make(width: 40, height: 20))
        let state = State(), counter = RenderCounter()
        self.state = state
        self.counter = counter
        maker = ThumbnailMaker<Int>(
            content: { .init(source: source, base: state.settings, mask: nil) },
            render: { small, _ in
                counter.increment()
                Thread.sleep(forTimeInterval: 0.05)   // 作っている途中に、次の頼みが届くようにする
                return [0: SendableImage(cgImage: small)]
            },
            publish: { state.published.append($0) })
    }

    /// できた見本を受け取るまで待つ（最大 3 秒）。そのあと少し待って、余分に作っていないかも見られるようにする
    private func waitForPublished(_ count: Int) async throws {
        for _ in 0..<60 where state.published.count < count {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test("作っている途中に何度頼まれても、内容が同じなら、作るのは 1 回だけ")
    func coalescesSameRequests() async throws {
        for _ in 0..<5 { maker.request() }
        try await waitForPublished(1)
        #expect(counter.count == 1)
        #expect(state.published.count == 1)
        #expect(state.published.first?[0] != nil)
    }

    @Test("作っている途中に内容が変わったら、終わってから最新の内容でもう 1 回だけ作る")
    func remakesOnceWithLatestContent() async throws {
        maker.request()
        // 作っている途中に、設定を何度も変えて頼む
        for value in [10.0, 20.0, 30.0] {
            state.settings.exposure = value
            maker.request()
        }
        try await waitForPublished(2)
        #expect(counter.count == 2)          // 最初の 1 回と、最新の内容での 1 回
        #expect(state.published.count == 2)
    }

    @Test("作り終えたあとに頼まれても、内容が同じなら作り直さない。変わっていれば作り直す")
    func skipsUnchangedContent() async throws {
        maker.request()
        try await waitForPublished(1)
        maker.request()                       // 同じ内容
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1)

        state.settings.exposure = 50          // 内容が変わった
        maker.request()
        try await waitForPublished(2)
        #expect(counter.count == 2)
    }
}
