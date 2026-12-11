import AppKit
import Testing
@testable import Arnuo

/// The calculation that moves the other images when one is zoomed or panned in the compare view
@Suite("Compare zoom sync")
struct CompareSyncTests {
    /// The area showing the image
    let area = CGSize(width: 1000, height: 800)
    /// The maximum scale (400%, the same as CanvasView)
    let maxScale: CGFloat = 4

    private func isClose(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.0001 }

    @Test("Images of the same size get exactly the same zoom factor and position")
    func sameSizeImages() {
        let size = CGSize(width: 4000, height: 3000)
        let synced = CanvasView.syncedView(zoomFactor: 2, relativeOffset: CGPoint(x: 0.1, y: -0.05),
                                           imageSize: size, area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 2)
        let fit = CanvasView.fitScale(imageSize: size, area: area)
        let relative = CanvasView.relativeOffset(synced.offset, imageSize: size, scale: fit * synced.zoomFactor)
        #expect(isClose(relative.x, 0.1) && isClose(relative.y, -0.05))
    }

    @Test("Images of different sizes show the same relative area of the image")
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

    @Test("Doesn't exceed the zoom limit (small images can't be zoomed as far as large ones)")
    func zoomIsLimitedPerImage() {
        // For an image smaller than the area, actual size (scale 1) is the fitted size, so up to 4×
        let small = CGSize(width: 800, height: 600)
        let synced = CanvasView.syncedView(zoomFactor: 8, relativeOffset: .zero, imageSize: small,
                                           area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 4)
        // A large image can be zoomed further (4000 × 3000 fits at 0.25×, so up to 16×)
        let large = CGSize(width: 4000, height: 3000)
        let largeSynced = CanvasView.syncedView(zoomFactor: 8, relativeOffset: .zero, imageSize: large,
                                                area: area, maxScale: maxScale)
        #expect(largeSynced.zoomFactor == 8)
    }

    @Test("Doesn't go below fit to window")
    func zoomIsAtLeastFit() {
        let synced = CanvasView.syncedView(zoomFactor: 0.5, relativeOffset: .zero,
                                           imageSize: CGSize(width: 4000, height: 3000), area: area, maxScale: maxScale)
        #expect(synced.zoomFactor == 1)
    }

    @Test("Doesn't show beyond the image's edges (positions past an edge stop at the edge)")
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

    @Test("When fitted to the window, the position stays centered")
    func fittedImageStaysCentered() {
        let synced = CanvasView.syncedView(zoomFactor: 1, relativeOffset: CGPoint(x: 0.3, y: 0.3),
                                           imageSize: CGSize(width: 4000, height: 3000), area: area, maxScale: maxScale)
        #expect(synced.offset == .zero)
    }

    @Test("Remembers one image's zoom factor and position so images loaded later can match")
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
