import AppKit
import Testing
@testable import Arnuo

/// 画像を表示する部品（CanvasView）の、拡大・縮小・移動
@MainActor
@Suite("Canvas view")
struct CanvasViewTests {
    /// 画像を表示する領域の大きさ
    static let area = CGSize(width: 1000, height: 800)

    /// 表示した画像と、その部品
    struct Fixture {
        let folder: TemporaryFolder
        let canvas: CanvasView
        /// 縮尺が変わったときに知らされた、最後の値（縮尺・最小・最大）
        let lastZoomState: () -> (scale: CGFloat, minScale: CGFloat, maxScale: CGFloat)?
        /// 使う人がズームを操作したと知らされた回数
        let userZoomCount: () -> Int
    }

    /// 指定した大きさの画像を読み込んで表示し、読み込み終えるまで待つ
    private func makeCanvas(width: Int = 4000, height: Int = 3000,
                            configure: (CanvasView) -> Void = { _ in }) async throws -> Fixture {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("image.png", width: width, height: height)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        var state: (scale: CGFloat, minScale: CGFloat, maxScale: CGFloat)?
        var userZooms = 0
        canvas.onZoomStateChange = { state = ($0, $1, $2) }
        canvas.onUserZoom = { userZooms += 1 }
        configure(canvas)
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        return Fixture(folder: folder, canvas: canvas, lastZoomState: { state }, userZoomCount: { userZooms })
    }

    private func isClose(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.0001 }

    // MARK: - ウィンドウに合わせた表示

    @Test("読み込むと、ウィンドウに合わせた大きさで表示し、縮尺の範囲を知らせる")
    func fitsImageToWindow() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        // 4000 × 3000 を 1000 × 800 に収めると 25%
        #expect(isClose(canvas.displayScale, 0.25))
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
        let state = try #require(fixture.lastZoomState())
        #expect(isClose(state.scale, 0.25) && isClose(state.minScale, 0.25) && isClose(state.maxScale, 4))
    }

    @Test("ウィンドウより小さな画像は、引き伸ばさずに実寸で表示する")
    func smallImageIsNotEnlarged() async throws {
        let fixture = try await makeCanvas(width: 500, height: 400)
        #expect(isClose(fixture.canvas.displayScale, 1))
        #expect(fixture.canvas.isFittedToWindow)
    }

    // MARK: - 拡大・縮小

    @Test("拡大すると縮尺が上がり、使う人の操作として知らせる")
    func zoomIn() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        canvas.zoom(by: 2, animated: false)
        #expect(isClose(canvas.displayScale, 0.5))
        #expect(isClose(canvas.zoomLevel, 2))
        #expect(!canvas.isFittedToWindow)
        #expect(fixture.userZoomCount() == 1)
        #expect(isClose(try #require(fixture.lastZoomState()).scale, 0.5))
    }

    @Test("400% より大きくはならない")
    func zoomIsLimitedToMaximum() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 100, animated: false)
        #expect(isClose(canvas.displayScale, 4))
    }

    @Test("ウィンドウに合わせた表示より小さくはならない")
    func zoomIsLimitedToFit() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.zoom(by: 0.01, animated: false)
        #expect(isClose(canvas.displayScale, 0.25))
        #expect(canvas.isFittedToWindow)
    }

    @Test("縮尺を直接指定できる（スライダー・縮尺のメニュー）")
    func setScale() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.setScale(1)
        #expect(isClose(canvas.displayScale, 1))
    }

    @Test("指定した点を中心に拡大すると、その点の近くが見えるように位置がずれる")
    func zoomAroundAnchor() async throws {
        let canvas = try await makeCanvas().canvas
        // 左上の角を中心に 2 倍にする。画像は 2000 × 1500 になり、右下へずれる（端で止まる）
        canvas.zoom(by: 2, anchor: .zero, animated: false)
        #expect(isClose(canvas.displayOffset.x, 500))
        #expect(isClose(canvas.displayOffset.y, 350))
    }

    @Test("元に戻すと、ウィンドウに合わせた表示になる")
    func resetZoom() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 3, anchor: .zero, animated: false)
        canvas.resetZoom(animated: false)
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
        #expect(isClose(canvas.displayScale, 0.25))
    }

    // MARK: - 移動

    @Test("移動は、画像の端が表示領域の内側に入らないところで止まる")
    func panIsClampedToEdges() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)   // 2000 × 1500
        canvas.pan(dx: 10_000, dy: -10_000)
        #expect(isClose(canvas.displayOffset.x, 500))
        #expect(isClose(canvas.displayOffset.y, -350))
        canvas.pan(dx: -300, dy: 100)
        #expect(isClose(canvas.displayOffset.x, 200))
        #expect(isClose(canvas.displayOffset.y, -250))
    }

    @Test("ウィンドウに合わせて表示しているときは、移動しない")
    func panDoesNothingWhenFitted() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.pan(dx: 100, dy: 100)
        #expect(canvas.displayOffset == .zero)
    }

    // MARK: - スライドショー中・回転

    @Test("ズームを止めているとき（スライドショー中）は、拡大も移動もしない")
    func zoomLockedIgnoresZoomAndPan() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoomLocked = true
        canvas.zoom(by: 2, animated: false)
        canvas.pan(dx: 100, dy: 0)
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
    }

    @Test("ズームを止めると、拡大していた表示はウィンドウに合わせた表示に戻る")
    func lockingZoomResetsZoom() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.zoomLocked = true
        try await waitUntilFitted(canvas)
        #expect(canvas.isFittedToWindow)
    }

    @Test("回すと、ウィンドウに合わせた表示に戻り、縦横を入れ替えた大きさで合わせる")
    func rotationRefits() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.quarterTurns = 1
        // 縦長（3000 × 4000）を 1000 × 800 に収めると 20%
        #expect(canvas.isFittedToWindow)
        #expect(isClose(canvas.displayScale, 0.2))
    }

    /// アニメーションでウィンドウに合わせた表示に戻るまで待つ
    private func waitUntilFitted(_ canvas: CanvasView) async throws {
        for _ in 0..<100 where !canvas.isFittedToWindow {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - 比較表示の連動

    @Test("ほかの画像の拡大率と位置に合わせる")
    func applySyncedView() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.applySyncedView(zoomFactor: 2, relativeOffset: CGPoint(x: 0.1, y: 0))
        #expect(isClose(canvas.zoomLevel, 2))
        // 画像は 2000 × 1500 なので、幅の 10% = 200 ポイント
        #expect(isClose(canvas.displayOffset.x, 200))
    }

    @Test("あとから読み込み終えた画像も、ほかの画像の拡大率と位置に合わせる")
    func adoptsSyncedViewOnLoad() async throws {
        let canvas = try await makeCanvas { canvas in
            canvas.syncedViewState = { (zoomFactor: 3, relativeOffset: CGPoint(x: 0, y: 0.05)) }
        }.canvas
        #expect(isClose(canvas.zoomLevel, 3))
        // 画像は 3000 × 2250 なので、高さの 5% = 112.5 ポイント
        #expect(isClose(canvas.displayOffset.y, 112.5))
    }

    // MARK: - 動く画像

    @Test("APNG は再生し、止めておく間は再生せず、解除するとまた再生する")
    func pausesAnimatedImage() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        #expect(canvas.isAnimating)

        canvas.isAnimationPaused = true
        #expect(!canvas.isAnimating)

        canvas.isAnimationPaused = false
        #expect(canvas.isAnimating)
    }

    @Test("止めておく間に読み込んだ動く画像は、再生を始めない")
    func pausedCanvasDoesNotStartAnimation() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.isAnimationPaused = true
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        #expect(!canvas.isAnimating)
    }

    // MARK: - 上下に重なっているツールバー

    @Test("上下に重なっているツールバーの分を除いた領域に、画像を合わせる")
    func fitsImageBetweenInsets() async throws {
        // 1000 × 800 から上 100・下 100 を除いた 1000 × 600 に、2000 × 2000 を収めると 30%
        let fixture = try await makeCanvas(width: 2000, height: 2000) { canvas in
            canvas.topInset = 100
            canvas.bottomInset = 100
        }
        #expect(isClose(fixture.canvas.displayScale, 0.3))
        #expect(fixture.canvas.isFittedToWindow)
    }

    @Test("余白がなければ、ウィンドウ全体に画像を合わせる")
    func fitsImageWithoutInsets() async throws {
        // 1000 × 800 に、2000 × 2000 を収めると 40%
        let fixture = try await makeCanvas(width: 2000, height: 2000)
        #expect(isClose(fixture.canvas.displayScale, 0.4))
    }

    @Test("拡大した画像をビューの外に描かない（比較表示で隣の画像に重ならない）")
    func clipsToBounds() {
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        #expect(canvas.clipsToBounds)
        #expect(canvas.layer?.masksToBounds == true)
    }
}
