import AppKit
import Testing
@testable import Bizen

/// 比較表示で、1 枚を拡大・移動したときに、ほかの画像を同じように動かす計算
@Suite("Compare zoom sync")
struct CompareSyncTests {
    /// 画像を表示する領域
    let area = CGSize(width: 1000, height: 800)
    /// 拡大できる最大の縮尺（CanvasView と同じ 400%）
    let maxScale: CGFloat = 4

    private func isClose(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.0001 }

    @Test("同じ大きさの画像なら、拡大率も表示位置もそのまま同じになる")
    func sameSizeImages() {
        let size = CGSize(width: 4000, height: 3000)
        let synced = CanvasView.syncedView(zoomFactor: 2, relativeOffset: CGPoint(x: 0.1, y: -0.05),
                                           imageSize: size, area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 2)
        let fit = CanvasView.fitScale(imageSize: size, area: area)
        let relative = CanvasView.relativeOffset(synced.offset, imageSize: size, scale: fit * synced.zoomFactor)
        #expect(isClose(relative.x, 0.1) && isClose(relative.y, -0.05))
    }

    @Test("大きさの違う画像でも、画像の中の同じあたり（割合）を表示する")
    func differentSizeImages() {
        let small = CGSize(width: 2000, height: 1500)
        let large = CGSize(width: 6000, height: 4500)
        let relative = CGPoint(x: 0.2, y: 0.1)
        let a = CanvasView.syncedView(zoomFactor: 3, relativeOffset: relative, imageSize: small,
                                      area: area, maxScale: maxScale)
        let b = CanvasView.syncedView(zoomFactor: 3, relativeOffset: relative, imageSize: large,
                                      area: area, maxScale: maxScale)
        let ra = CanvasView.relativeOffset(a.offset, imageSize: small,
                                           scale: CanvasView.fitScale(imageSize: small, area: area) * a.zoomFactor)
        let rb = CanvasView.relativeOffset(b.offset, imageSize: large,
                                           scale: CanvasView.fitScale(imageSize: large, area: area) * b.zoomFactor)
        #expect(isClose(ra.x, rb.x) && isClose(ra.y, rb.y))
    }

    @Test("拡大できる限度を超えない（小さな画像は、大きな画像ほど拡大できない）")
    func zoomIsLimitedPerImage() {
        // 領域より小さな画像は、実寸（縮尺 1）がウィンドウに合わせた大きさになるので、最大 4 倍まで
        let small = CGSize(width: 800, height: 600)
        let synced = CanvasView.syncedView(zoomFactor: 8, relativeOffset: .zero, imageSize: small,
                                           area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 4)
        // 大きな画像は、もっと拡大できる（4000 × 3000 は 0.25 倍で収まるので、16 倍まで）
        let large = CGSize(width: 4000, height: 3000)
        let largeSynced = CanvasView.syncedView(zoomFactor: 8, relativeOffset: .zero, imageSize: large,
                                                area: area, maxScale: maxScale)
        #expect(largeSynced.zoomFactor == 8)
    }

    @Test("ウィンドウに合わせた表示より小さくはしない")
    func zoomIsAtLeastFit() {
        let synced = CanvasView.syncedView(zoomFactor: 0.5, relativeOffset: .zero,
                                           imageSize: CGSize(width: 4000, height: 3000), area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 1)
    }

    @Test("画像の端より外は見せない（端を越える位置は、端で止める）")
    func offsetIsClampedToImageEdges() {
        let size = CGSize(width: 4000, height: 3000)
        let synced = CanvasView.syncedView(zoomFactor: 2, relativeOffset: CGPoint(x: 0.9, y: -0.9),
                                           imageSize: size, area: area, maxScale: maxScale)
        let scale = CanvasView.fitScale(imageSize: size, area: area) * 2
        let maxX = (size.width * scale - area.width) / 2
        let maxY = (size.height * scale - area.height) / 2
        #expect(isClose(synced.offset.x, maxX))
        #expect(isClose(synced.offset.y, -maxY))
    }

    @Test("ウィンドウに合わせた表示では、位置は真ん中のまま")
    func fittedImageStaysCentered() {
        let synced = CanvasView.syncedView(zoomFactor: 1, relativeOffset: CGPoint(x: 0.3, y: 0.3),
                                           imageSize: CGSize(width: 4000, height: 3000), area: area, maxScale: maxScale)
        #expect(synced.offset == .zero)
    }

    @Test("どれか 1 枚の拡大率と位置を覚えて、あとから読み込んだ画像を合わせられるようにする")
    @MainActor
    func syncRemembersState() {
        let sync = CompareZoomSync()
        let first = CanvasView()
        let second = CanvasView()
        sync.register(first)
        sync.register(second)
        sync.viewChanged(first, zoomFactor: 2.5, relativeOffset: CGPoint(x: 0.1, y: 0.2))
        #expect(sync.state?.zoomFactor == 2.5)
        #expect(sync.state?.relativeOffset == CGPoint(x: 0.1, y: 0.2))
        sync.resetAll()
        #expect(sync.state == nil)
    }
}
