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

    // MARK: - The shared zoom limit

    @Test("Compared images share the lowest of their zoom limits (images still loading don't count)")
    func sharedLimitIsLowest() {
        #expect(CompareZoomSync.sharedLimit(of: []) == nil)
        #expect(CompareZoomSync.sharedLimit(of: [nil, nil]) == nil)
        // A small screenshot (limit 4) and a large photo (limit 27): 4
        #expect(CompareZoomSync.sharedLimit(of: [27, 4]) == 4)
        #expect(CompareZoomSync.sharedLimit(of: [nil, 27]) == 27)
    }

    @Test("Zooming a compared image stops at the shared limit, and the toolbar's maximum is that limit")
    @MainActor
    func zoomStopsAtSharedLimit() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("large.png", width: 4000, height: 3000)
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 750))
        var reported: (scale: CGFloat, min: CGFloat, max: CGFloat)?
        canvas.onZoomStateChange = { reported = ($0, $1, $2) }
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        // 4000 × 3000 fits at 0.25, so by itself it goes up to 16×
        #expect(abs(canvas.ownZoomLimit - 16) < 0.0001)
        canvas.zoom(by: 8, animated: false)
        #expect(abs(canvas.zoomLevel - 8) < 0.0001)

        // A smaller compared image can only reach 4×: this one comes back to 4× and stops there
        canvas.sharedZoomLimit = 4
        #expect(abs(canvas.zoomLevel - 4) < 0.0001)
        canvas.zoom(by: 2, animated: false)
        #expect(abs(canvas.zoomLevel - 4) < 0.0001)
        // The toolbar's menu and slider stop at 4× this image's fit scale (100%), not at 400%
        #expect(abs((reported?.max ?? 0) - 1) < 0.0001)

        // The smaller image unchecked: its own limit again
        canvas.sharedZoomLimit = nil
        canvas.zoom(by: 2, animated: false)
        #expect(abs(canvas.zoomLevel - 8) < 0.0001)
        #expect(abs((reported?.max ?? 0) - 4) < 0.0001)
    }

    @Test("The first compared image is the model's canvas, and every image gets the lowest limit")
    @MainActor
    func syncSetsSharedLimitAndFirstCanvas() async throws {
        let folder = try TemporaryFolder()
        let small = try folder.writeImage("small.png", width: 800, height: 600)
        let large = try folder.writeImage("large.png", width: 4000, height: 3000)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let sync = CompareZoomSync()
        sync.model = model
        var views: [CanvasView] = []
        for (order, url) in [large, small].enumerated() {
            let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 750))
            view.onZoomStateChange = { [weak sync, weak view] in
                guard let sync, let view else { return }
                sync.zoomStateChanged(view, scale: $0, minScale: $1, maxScale: $2)
            }
            sync.register(view)
            sync.setOrder(order, of: view)
            view.source = .init(url: url, modified: nil)
            views.append(view)
        }
        #expect(model.canvas === views[0])
        for _ in 0..<250 where views.contains(where: { !$0.hasImage }) || sync.sharedLimit != 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The large image (by itself 16×) is limited to the small image's 4×
        #expect(sync.sharedLimit == 4)
        #expect(views.allSatisfy { $0.sharedZoomLimit == 4 })
        #expect(abs(views[0].zoomLimit - 4) < 0.0001)
        #expect(model.canvas === views[0])
    }

    @Test("The keys and the toolbar zoom the first loaded image (an image that couldn't be read can't be zoomed)")
    func primaryIsFirstLoaded() {
        #expect(CompareZoomSync.primaryIndex(of: []) == nil)
        #expect(CompareZoomSync.primaryIndex(of: [(1, true), (0, true)]) == 1)
        // The leftmost couldn't be read (or hasn't loaded yet): the next one
        #expect(CompareZoomSync.primaryIndex(of: [(0, false), (1, true)]) == 1)
        // None loaded yet: the leftmost
        #expect(CompareZoomSync.primaryIndex(of: [(1, false), (0, false)]) == 1)
    }

    /// Loads images in compare panes registered with a sync, in this order, and waits until they have loaded or failed
    @MainActor
    private func makePanes(_ urls: [URL], sync: CompareZoomSync) async throws -> [CanvasView] {
        var views: [CanvasView] = []
        for (order, url) in urls.enumerated() {
            let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 750))
            view.onZoomStateChange = { [weak sync, weak view] in
                guard let sync, let view else { return }
                sync.zoomStateChanged(view, scale: $0, minScale: $1, maxScale: $2)
            }
            sync.register(view)
            sync.setOrder(order, of: view)
            view.source = .init(url: url, modified: nil)
            views.append(view)
        }
        return views
    }

    @Test("Taking the smallest image out of the comparison raises the shared limit at once")
    @MainActor
    func removingSmallestRaisesLimit() async throws {
        let folder = try TemporaryFolder()
        let large = try folder.writeImage("large.png", width: 4000, height: 3000)
        let small = try folder.writeImage("small.png", width: 800, height: 600)
        let sync = CompareZoomSync()
        let views = try await makePanes([large, small], sync: sync)
        // Wait for both: the small one alone would also give 4
        for _ in 0..<250 where !views.allSatisfy(\.hasImage) || sync.sharedLimit != 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sync.sharedLimit == 4)

        // The small image is unchecked, while the large one stays where it is (nothing else changes)
        sync.remove(views[1])
        #expect(abs((sync.sharedLimit ?? 0) - 16) < 0.0001)
        #expect(abs((views[0].sharedZoomLimit ?? 0) - 16) < 0.0001)
    }

    @Test("With an unreadable image on the left, the keys and the toolbar zoom the next image")
    @MainActor
    func unreadableLeftmostIsSkipped() async throws {
        let folder = try TemporaryFolder()
        let broken = try folder.writeText("broken.png", "not an image")
        let image = try folder.writeImage("image.png", width: 800, height: 600)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let sync = CompareZoomSync()
        sync.model = model
        let views = try await makePanes([broken, image], sync: sync)
        for _ in 0..<250 where model.canvas !== views[1] {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.canvas === views[1])
        #expect(!views[0].hasImage)
    }

    @Test("When the comparison ends, removing its panes doesn't take the model's canvas from the normal view")
    @MainActor
    func endingComparisonKeepsNormalCanvas() async throws {
        let folder = try TemporaryFolder()
        let a = try folder.writeImage("a.png", width: 800, height: 600)
        let b = try folder.writeImage("b.png", width: 800, height: 600)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: a)
        let sync = CompareZoomSync()
        sync.model = model
        let views = try await makePanes([a, b], sync: sync)
        #expect(model.canvas === views[0])

        // The comparison has ended (not comparing), and the normal view has made itself the canvas
        #expect(!model.isComparing)
        let normal = CanvasView()
        model.canvas = normal
        // Then the panes are taken away, the first one first
        sync.remove(views[0])
        sync.remove(views[1])
        #expect(model.canvas === normal)

        // Panes taken away no longer report to the sync, so one that finishes loading afterward doesn't take it either
        let disconnected = views.allSatisfy { $0.onZoomStateChange == nil && $0.onViewChange == nil && $0.syncedViewState == nil }
        #expect(disconnected)
        for _ in 0..<250 where !views.allSatisfy(\.hasImage) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let loaded = views.allSatisfy(\.hasImage)
        #expect(loaded)
        #expect(model.canvas === normal)
    }

    @Test("An image added after the shared limit is set gets it too, even when the limit stays the same")
    @MainActor
    func addedImageGetsSharedLimit() async throws {
        let folder = try TemporaryFolder()
        let small = try folder.writeImage("small.png", width: 800, height: 600)
        let large = try folder.writeImage("large.png", width: 4000, height: 3000)
        let added = try folder.writeImage("added.png", width: 4000, height: 3000)
        let sync = CompareZoomSync()
        let views = try await makePanes([small, large], sync: sync)
        for _ in 0..<250 where !views.allSatisfy(\.hasImage) || sync.sharedLimit != 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sync.sharedLimit == 4)

        // A third, large image is checked: the shared limit stays 4
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 1000, height: 750))
        view.onZoomStateChange = { [weak sync, weak view] in
            guard let sync, let view else { return }
            sync.zoomStateChanged(view, scale: $0, minScale: $1, maxScale: $2)
        }
        sync.register(view)
        sync.setOrder(2, of: view)
        view.source = .init(url: added, modified: nil)
        for _ in 0..<250 where !view.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(sync.sharedLimit == 4)
        #expect(view.sharedZoomLimit == 4)
        view.zoom(by: 8, animated: false)
        #expect(abs(view.zoomFactor - 4) < 0.0001)
        withExtendedLifetime(views) {}
    }

    @Test("The toolbar gets the first image's zoom limit as it is after the shared limit changed, not the one it reported before")
    @MainActor
    func toolbarGetsCurrentLimit() async throws {
        let folder = try TemporaryFolder()
        let first = try folder.writeImage("first.png", width: 1600, height: 1200)
        let large = try folder.writeImage("large.png", width: 4000, height: 3000)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let sync = CompareZoomSync()
        sync.model = model
        let views = try await makePanes([first, large], sync: sync)
        for _ in 0..<250 where !views.allSatisfy(\.hasImage) {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The first image sets the limit (1600 px in 1000 px: fit 0.625, 400% is 6.4×)
        #expect(abs((sync.sharedLimit ?? 0) - 6.4) < 0.0001)

        // The window narrows: the first image's own limit rises, and so does the shared one.
        // Its report carries the limit from before the shared one changed
        views[0].setFrameSize(NSSize(width: 800, height: 600))
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(abs((sync.sharedLimit ?? 0) - 8) < 0.0001)
        #expect(abs(model.zoom.maxScale - 4) < 0.0001)
    }
}
