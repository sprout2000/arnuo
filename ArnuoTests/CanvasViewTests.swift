import AppKit
import Testing
@testable import Arnuo

/// Zooming and panning in the image view (CanvasView)
@MainActor
@Suite("Canvas view")
struct CanvasViewTests {
    /// The size of the area showing the image
    static let area = CGSize(width: 1000, height: 800)

    /// The shown image and its view
    struct Fixture {
        let folder: TemporaryFolder
        let canvas: CanvasView
        /// The last values reported when the scale changed (scale, minimum, maximum)
        let lastZoomState: () -> (scale: CGFloat, minScale: CGFloat, maxScale: CGFloat)?
        /// How many times the user's zooming was reported
        let userZoomCount: () -> Int
    }

    /// Loads and shows an image of the given size (or the file write makes), and waits until it's loaded
    private func makeCanvas(width: Int = 4000, height: Int = 3000,
                            configure: (CanvasView) -> Void = { _ in },
                            write: ((TemporaryFolder) throws -> URL)? = nil) async throws -> Fixture {
        let folder = try TemporaryFolder()
        let url = try write?(folder) ?? folder.writeImage("image.png", width: width, height: height)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        var state: (scale: CGFloat, minScale: CGFloat, maxScale: CGFloat)?
        var userZooms = 0
        canvas.onZoomStateChange = { state = ($0, $1, $2) }
        canvas.onUserZoom = { userZooms += 1 }
        // As a fresh folder listing would record it (the files' identifiers now on disk)
        canvas.listedIdentity = { url in
            try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier
        }
        configure(canvas)
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        return Fixture(folder: folder, canvas: canvas, lastZoomState: { state }, userZoomCount: { userZooms })
    }

    private func isClose(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.0001 }

    @Test("An SVG is drawn on the layer at exactly the displayed pixels, at most the texture limit and maxVectorPixels",
          arguments: [(1000, 1000), (8000, 8000), (40000, 11585)])
    func drawsSVGAtDisplayedPixels(width: Int, expected: Int) async throws {
        // Red in the top-left quarter only
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="4000" height="2000"><rect width="2000" height="1000" fill="red"/></svg>"#
        let fixture = try await makeCanvas(write: { try $0.writeText("a.svg", svg) })
        let canvas = fixture.canvas
        // pixelSize already has the screen's scale: it isn't applied again (twice as large on Retina).
        // Zoomed far in, it's capped at the texture limit and maxVectorPixels (64 MP) in all
        let shown = try #require(canvas.layerContents(pixelSize: CGSize(width: width, height: width / 2)))
        #expect(shown.width == expected && shown.height == expected / 2)
        // Upright: red at the top left, not at the bottom left
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(shown, in: CGRect(x: 0, y: 0, width: 4, height: 2))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixels[0] > 200 && pixels[3] > 200)            // Top row, left: red and opaque
        #expect(pixels[16 + 3] < 50)                              // Bottom row, left: transparent
    }

    @Test("An SVG back at its drawn size before the redraw doesn't skip stretching on the next size change")
    func svgRedrawWaitsAfterReturningToDrawnSize() async throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="400" height="200"><rect width="400" height="200" fill="red"/></svg>"#
        let fixture = try await makeCanvas(write: { try $0.writeText("a.svg", svg) })
        let canvas = fixture.canvas
        let small = CGSize(width: 100, height: 50), large = CGSize(width: 200, height: 100)
        #expect(canvas.layerContents(pixelSize: small)?.width == 100)
        // Zooming: the last drawing is stretched until the size settles
        #expect(canvas.layerContents(pixelSize: large)?.width == 100)
        try await Task.sleep(for: .milliseconds(300))
        // Back at the drawn size when it settles: nothing to draw
        #expect(canvas.layerContents(pixelSize: small)?.width == 100)
        // The next zoom is stretched again rather than drawn in full on its first frame
        #expect(canvas.layerContents(pixelSize: large)?.width == 100)
        // and drawn at its size once it settles
        try await Task.sleep(for: .milliseconds(300))
        #expect(canvas.layerContents(pixelSize: large)?.width == 200)
    }

    // MARK: - Fit to window

    @Test("After loading, shows the image fitted to the window and reports the scale range")
    func fitsImageToWindow() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        // 4000 × 3000 fitted into 1000 × 800 is 25%
        #expect(isClose(canvas.displayScale, 0.25))
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
        let state = try #require(fixture.lastZoomState())
        #expect(isClose(state.scale, 0.25) && isClose(state.minScale, 0.25) && isClose(state.maxScale, 4))
    }

    @Test("Images smaller than the window are shown at actual size, not stretched")
    func smallImageIsNotEnlarged() async throws {
        let fixture = try await makeCanvas(width: 500, height: 400)
        #expect(isClose(fixture.canvas.displayScale, 1))
        #expect(fixture.canvas.isFittedToWindow)
    }

    // MARK: - Zooming

    @Test("Zooming in raises the scale and is reported as a user action")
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

    @Test("Doesn't go above 400%")
    func zoomIsLimitedToMaximum() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 100, animated: false)
        #expect(isClose(canvas.displayScale, 4))
    }

    @Test("Doesn't go below fit to window")
    func zoomIsLimitedToFit() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.zoom(by: 0.01, animated: false)
        #expect(isClose(canvas.displayScale, 0.25))
        #expect(canvas.isFittedToWindow)
    }

    @Test("The scale can be set directly (slider, zoom menu)")
    func setScale() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.setScale(1)
        #expect(isClose(canvas.displayScale, 1))
    }

    @Test("A scale chosen from the zoom menu is reached by animating, as zooming with keys is")
    func setScaleAnimated() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.setScale(1, animated: true)
        #expect(canvas.isZoomAnimating)
        #expect(canvas.displayScale < 1)
        for _ in 0..<100 where canvas.isZoomAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!canvas.isZoomAnimating)
        #expect(isClose(canvas.displayScale, 1))
    }

    @Test("Zooming around a point shifts the position so the area near that point stays visible")
    func zoomAroundAnchor() async throws {
        let canvas = try await makeCanvas().canvas
        // Zoom 2× around the top left corner. The image becomes 2000 × 1500 and shifts down and right (stopping at the edges)
        canvas.zoom(by: 2, anchor: .zero, animated: false)
        #expect(isClose(canvas.displayOffset.x, 500))
        #expect(isClose(canvas.displayOffset.y, 350))
    }

    @Test("Resetting returns to fit to window")
    func resetZoom() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 3, anchor: .zero, animated: false)
        canvas.resetZoom(animated: false)
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
        #expect(isClose(canvas.displayScale, 0.25))
    }

    // MARK: - Panning

    @Test("Panning stops before the image's edges come inside the view")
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

    @Test("Doesn't pan when fitted to the window")
    func panDoesNothingWhenFitted() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.pan(dx: 100, dy: 100)
        #expect(canvas.displayOffset == .zero)
    }

    // MARK: - Slideshow and rotation

    @Test("With zooming locked (during a slideshow), neither zooming nor panning works")
    func zoomLockedIgnoresZoomAndPan() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoomLocked = true
        canvas.zoom(by: 2, animated: false)
        canvas.pan(dx: 100, dy: 0)
        #expect(canvas.isFittedToWindow)
        #expect(canvas.displayOffset == .zero)
    }

    @Test("Locking zoom returns a zoomed-in view to fit to window")
    func lockingZoomResetsZoom() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.zoomLocked = true
        try await waitUntilFitted(canvas)
        #expect(canvas.isFittedToWindow)
    }

    @Test("Rotating returns to fit to window, fitting with width and height swapped")
    func rotationRefits() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.zoom(by: 2, animated: false)
        canvas.quarterTurns = 1
        // A portrait image (3000 × 4000) fitted into 1000 × 800 is 20%
        #expect(canvas.isFittedToWindow)
        #expect(isClose(canvas.displayScale, 0.2))
    }

    @Test("Moving to another image keeps the shown image unturned until the new one appears with its rotation")
    func rotationComesWithNewImage() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        let next = try fixture.folder.writeImage("next.png", width: 4000, height: 3000)
        canvas.show(.init(url: next, modified: nil), quarterTurns: 1)
        // Still showing the previous image, not turned (4000 × 3000 fitted into 1000 × 800 is 25%)
        #expect(canvas.quarterTurns == 0)
        #expect(isClose(canvas.displayScale, 0.25))
        for _ in 0..<250 where canvas.quarterTurns != 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        // The new image appears turned (3000 × 4000 fitted is 20%)
        #expect(canvas.quarterTurns == 1)
        #expect(isClose(canvas.displayScale, 0.2))

        // For the same image, the rotation applies right away
        canvas.show(.init(url: next, modified: nil), quarterTurns: 2)
        #expect(canvas.quarterTurns == 2)
    }

    @Test("Renaming the shown image keeps it as it is, without reloading or resetting the zoom")
    func renameKeepsView() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        let url = fixture.folder.file("image.png")
        let identity = try fileIdentifier(of: url)
        // The file identifier becomes known (e.g. once the folder is listed). It's the same image
        canvas.show(.init(url: url, modified: nil, identity: identity), quarterTurns: 0)
        canvas.zoom(by: 2, animated: false)
        let renamed = fixture.folder.file("renamed.png")
        try FileManager.default.moveItem(at: url, to: renamed)
        canvas.show(.init(url: renamed, modified: nil, identity: identity), quarterTurns: 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(isClose(canvas.zoomLevel, 2))

        // Changing only the letter case is a rename too (on case-insensitive disks the old spelling still opens the file)
        let recased = fixture.folder.file("RENAMED.png")
        try FileManager.default.moveItem(at: renamed, to: recased)
        canvas.show(.init(url: recased, modified: nil, identity: identity), quarterTurns: 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(isClose(canvas.zoomLevel, 2))
        try FileManager.default.moveItem(at: recased, to: renamed)
        canvas.show(.init(url: renamed, modified: nil, identity: identity), quarterTurns: 0)

        // A hard link to the same file (same identifier, and the other name still holds it) is another image
        let link = fixture.folder.file("link.png")
        try FileManager.default.linkItem(at: renamed, to: link)
        canvas.show(.init(url: link, modified: nil, identity: identity), quarterTurns: 0)
        try await waitUntilFitted(canvas)
        #expect(canvas.isFittedToWindow)
        canvas.zoom(by: 2, animated: false)

        // Another file (a different identifier) is loaded and fitted again
        let other = try fixture.folder.writeImage("other.png", width: 4000, height: 3000)
        canvas.show(.init(url: other, modified: nil, identity: try fileIdentifier(of: other)), quarterTurns: 0)
        try await waitUntilFitted(canvas)
        #expect(canvas.isFittedToWindow)
    }

    @Test("Swapping the shown image's name with another's keeps it as it is, without reloading or resetting the zoom")
    func nameSwapKeepsView() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        let a = fixture.folder.file("image.png")
        let b = try fixture.folder.writeImage("other.png", width: 2000, height: 2000)
        let identity = try fileIdentifier(of: a)
        canvas.show(.init(url: a, modified: nil, identity: identity), quarterTurns: 0)
        canvas.zoom(by: 2, animated: false)

        // Swap the names: the shown file is now other.png, and image.png holds the other file
        let temporary = fixture.folder.file("swap")
        try FileManager.default.moveItem(at: a, to: temporary)
        try FileManager.default.moveItem(at: b, to: a)
        try FileManager.default.moveItem(at: temporary, to: b)
        canvas.show(.init(url: b, modified: nil, identity: identity), quarterTurns: 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(isClose(canvas.zoomLevel, 2))
        #expect(!canvas.isFittedToWindow)
    }

    @Test("A file that replaced the shown image under the same name and date is loaded (e.g. a copy that kept its date)")
    func replacementWithSameDateIsLoaded() async throws {
        let fixture = try await makeCanvas()
        let canvas = fixture.canvas
        let url = fixture.folder.file("image.png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        canvas.show(.init(url: url, modified: date, identity: try fileIdentifier(of: url)), quarterTurns: 0)
        try await Task.sleep(for: .milliseconds(300))
        // 4000 × 3000 fitted into 1000 × 800 is 25%
        #expect(isClose(canvas.displayScale, 0.25))

        // Another image (a new file) replaces it, with the same date
        let other = try fixture.folder.writeImage("other.png", width: 2000, height: 2000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: other.path)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: other)
        canvas.show(.init(url: url, modified: date, identity: try fileIdentifier(of: url)), quarterTurns: 0)
        // 2000 × 2000 fitted into 1000 × 800 is 40%
        for _ in 0..<100 where !isClose(canvas.displayScale, 0.4) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(isClose(canvas.displayScale, 0.4))
    }

    /// The file identifier of the file now at that location, as the folder listing records it
    private func fileIdentifier(of url: URL) throws -> UInt64 {
        try #require(try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier)
    }

    @Test("Moving to a sharper screen reloads a scaled-down image at the original size when it now lacks detail")
    func sharperScreenReloadsFullResolution() async throws {
        // Wider than any screen, so it's loaded scaled down to the screen's size
        let fixture = try await makeCanvas(width: 16000, height: 1000) { canvas in
            canvas.backingScaleOverride = 1   // A standard-resolution display
        }
        let canvas = fixture.canvas
        // Fitted into 1000 points at 1 pixel per point it's shown 1000 pixels wide: the scaled-down image is enough
        try await Task.sleep(for: .milliseconds(300))
        try #require(canvas.isReducedImage)

        // The window moves to a screen with more pixels per point: shown 16000 pixels wide, it needs the original size
        canvas.backingScaleOverride = 16
        try await Task.sleep(for: .milliseconds(300))
        #expect(canvas.isReducedImage)   // Nothing reloads by itself until the screen change is reported
        canvas.viewDidChangeBackingProperties()
        for _ in 0..<250 where canvas.isReducedImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!canvas.isReducedImage)
        #expect(canvas.isFittedToWindow)   // Still shown the same way
    }

    @Test("A zoom animation ends even if the area changes while it runs")
    func zoomAnimationEndsAfterAreaChange() async throws {
        // 4000 × 1000 in 1000 × 500 (800 minus 300 at the bottom) fits at 25%, by the width
        let fixture = try await makeCanvas(width: 4000, height: 1000) { canvas in
            canvas.bottomInset = 300
        }
        let canvas = fixture.canvas
        // Zoom in toward the bottom edge, so the target is at the bottom limit of the area
        canvas.zoom(by: 4, anchor: CGPoint(x: 500, y: 500))
        // The area gets taller (e.g. the thumbnail strip is hidden), so the bottom limit moves in
        canvas.bottomInset = 0
        for _ in 0..<100 where canvas.isZoomAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!canvas.isZoomAnimating)
        #expect(isClose(canvas.zoomLevel, 4))
    }

    /// Waits until the animation returns to fit to window
    private func waitUntilFitted(_ canvas: CanvasView) async throws {
        for _ in 0..<100 where !canvas.isFittedToWindow {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Linked zoom in the compare view

    @Test("Matches the other images' zoom factor and position")
    func applySyncedView() async throws {
        let canvas = try await makeCanvas().canvas
        canvas.applySyncedView(zoomFactor: 2, relativeOffset: CGPoint(x: 0.1, y: 0))
        #expect(isClose(canvas.zoomLevel, 2))
        // The image is 2000 × 1500, so 10% of the width = 200 points
        #expect(isClose(canvas.displayOffset.x, 200))
    }

    @Test("An image limited by its size passes on the other images' zoom and position, not its limits, when panned")
    func syncedLimitsAreNotReportedBack() async throws {
        var reported: (zoomFactor: CGFloat, relativeOffset: CGPoint)?
        // 1000 × 800 fits at 100%, so it can be zoomed only 4× (to 400%)
        let canvas = try await makeCanvas(width: 1000, height: 800) { canvas in
            canvas.onViewChange = { reported = ($0, $1) }
        }.canvas
        // Another image is zoomed 10× and moved far right, beyond this image's right edge
        canvas.applySyncedView(zoomFactor: 10, relativeOffset: CGPoint(x: 0.45, y: 0.2))
        #expect(isClose(canvas.zoomLevel, 4))
        canvas.reportViewChangeIfNeeded()
        #expect(reported == nil)   // Matching isn't reported back

        // Panning this image up and down passes on the other image's zoom and horizontal position
        canvas.pan(dx: 0, dy: -50)
        canvas.reportViewChangeIfNeeded()
        let panned = try #require(reported)
        #expect(isClose(panned.zoomFactor, 10))
        #expect(isClose(panned.relativeOffset.x, 0.45))
        #expect(!isClose(panned.relativeOffset.y, 0.2))

        // Once zoomed here, this image's own values are reported
        canvas.zoom(by: 0.5, animated: false)
        canvas.reportViewChangeIfNeeded()
        #expect(isClose(try #require(reported).zoomFactor, 2))
    }

    @Test("An image that finishes loading later also matches the other images' zoom factor and position")
    func adoptsSyncedViewOnLoad() async throws {
        let canvas = try await makeCanvas { canvas in
            canvas.syncedViewState = { (zoomFactor: 3, relativeOffset: CGPoint(x: 0, y: 0.05)) }
        }.canvas
        #expect(isClose(canvas.zoomLevel, 3))
        // The image is 3000 × 2250, so 5% of the height = 112.5 points
        #expect(isClose(canvas.displayOffset.y, 112.5))
    }

    // MARK: - Animated images

    @Test("Plays APNG, doesn't play while paused, and plays again when resumed")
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

    @Test("Plays an animated GIF with ImageIO, repeating it even when the file says once, and pauses it",
          arguments: ["no NETSCAPE block", "NETSCAPE repeats once"])
    func playsAnimatedGIF(kind: String) async throws {
        let folder = try TemporaryFolder()
        let file = folder.file("anim.gif")
        // No NETSCAPE block plays once per the GIF spec; a repeat count of 1 plays twice (4 frames)
        let url = kind == "no NETSCAPE block"
            ? try writeGIF(file, loopCount: 1)
            : try writeGIF(file, netscapeRepeats: 1)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        #expect(canvas.isAnimating)
        // Two frames of 0.05 seconds: frames keep arriving well past the plays the file asks for (at most 4 frames).
        // Waited for rather than counted after a set time: each frame is timed on the main thread from when the one
        // before was shown, and other tests running at once on the main thread can make them come about half as often
        for _ in 0..<250 where canvas.shownFrameCount <= 6 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(canvas.isAnimating)
        #expect(canvas.shownFrameCount > 6)

        canvas.isAnimationPaused = true
        #expect(!canvas.isAnimating)
        canvas.isAnimationPaused = false
        #expect(canvas.isAnimating)
    }

    @Test("A pause doesn't cut the frame on screen short: playing again keeps it for the time it had left")
    func pauseKeepsFrameTimeLeft() async throws {
        let folder = try TemporaryFolder()
        // Two frames of 1 second each
        let url = try writeGIF(folder.file("slow.gif"), delay: 1)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil)
        // Wait for a frame on screen with its time running (the timer is nil while the next frame is still decoding)
        for _ in 0..<250 where canvas.shownFrameCount == 0 || canvas.frameTimer == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let shown = canvas.shownFrameCount
        try #require(shown > 0)
        let due = try #require(canvas.frameTimer?.fireDate)

        // Pausing and playing again keep the time the frame on screen had left: the next frame is due when it was.
        // Both happen without waiting in between, so no frame can come meanwhile, however slow the machine is
        canvas.isAnimationPaused = true
        canvas.isAnimationPaused = false
        let resumed = try #require(canvas.frameTimer?.fireDate)
        #expect(abs(resumed.timeIntervalSince(due)) < 0.05)
        // ...but it does come once that time is up
        for _ in 0..<100 where canvas.shownFrameCount == shown {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(canvas.shownFrameCount > shown)
    }

    @Test("An animated image renamed while it plays keeps playing from the new name")
    func renamedAnimationKeepsPlaying() async throws {
        let folder = try TemporaryFolder()
        let url = try writeGIF(folder.file("anim.gif"))
        let identity = ViewerModel.fileIdentifier(of: url)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil, identity: identity)
        for _ in 0..<250 where canvas.shownFrameCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.shownFrameCount > 0)

        let renamed = folder.file("renamed.gif")
        try FileManager.default.moveItem(at: url, to: renamed)
        canvas.source = .init(url: renamed, modified: nil, identity: identity)
        let shown = canvas.shownFrameCount
        // Frames of 0.05 seconds keep arriving
        for _ in 0..<100 where canvas.shownFrameCount < shown + 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(canvas.isAnimating)
        #expect(canvas.shownFrameCount >= shown + 4)
    }

    @Test("An APNG that plays once stops at its end, and doesn't start over after a pause")
    func playOnceAnimationDoesNotRestart() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("once.png", loopCount: 1)
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        // Two frames of 0.1 seconds: it ends after about 0.2 seconds
        for _ in 0..<100 where canvas.isAnimating {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!canvas.isAnimating)

        canvas.isAnimationPaused = true
        canvas.isAnimationPaused = false
        #expect(!canvas.isAnimating)
    }

    @Test("An animated image stops playing while the window can't be seen, and plays again when it can")
    func hiddenWindowPausesAnimation() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        #expect(canvas.isAnimating)

        canvas.windowVisibilityChanged(isVisible: false)
        #expect(!canvas.isAnimating)
        // Resuming from the editor doesn't start it while the window is still hidden
        canvas.isAnimationPaused = true
        canvas.isAnimationPaused = false
        #expect(!canvas.isAnimating)

        canvas.windowVisibilityChanged(isVisible: true)
        #expect(canvas.isAnimating)
    }

    @Test("An animated image loaded while paused doesn't start playing")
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

    // MARK: - Toolbars overlaid above and below

    @Test("Fits the image to the area without the toolbars overlaid above and below")
    func fitsImageBetweenInsets() async throws {
        // 2000 × 2000 fitted into 1000 × 600 (1000 × 800 minus 100 at the top and bottom) is 30%
        let fixture = try await makeCanvas(width: 2000, height: 2000) { canvas in
            canvas.topInset = 100
            canvas.bottomInset = 100
        }
        #expect(isClose(fixture.canvas.displayScale, 0.3))
        #expect(fixture.canvas.isFittedToWindow)
    }

    @Test("Without insets, fits the image to the whole window")
    func fitsImageWithoutInsets() async throws {
        // 2000 × 2000 fitted into 1000 × 800 is 40%
        let fixture = try await makeCanvas(width: 2000, height: 2000)
        #expect(isClose(fixture.canvas.displayScale, 0.4))
    }

    @Test("Doesn't draw a zoomed image outside the view (so it doesn't overlap the neighbor in the compare view)")
    func clipsToBounds() {
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        #expect(canvas.clipsToBounds)
        #expect(canvas.layer?.masksToBounds == true)
    }

    // MARK: - VoiceOver

    @Test("For VoiceOver, is an image named after the shown file, following it to another image or a new name")
    func accessibilityNameFollowsImage() throws {
        let folder = try TemporaryFolder()
        let a = try folder.writeImage("a.png")
        let b = try folder.writeImage("b.png")
        let canvas = CanvasView(frame: NSRect(origin: .zero, size: Self.area))
        #expect(!canvas.isAccessibilityElement())

        canvas.source = .init(url: a, modified: nil)
        #expect(canvas.isAccessibilityElement())
        #expect(canvas.accessibilityRole() == .image)
        #expect(canvas.accessibilityLabel() == "a.png")

        canvas.source = .init(url: b, modified: nil)
        #expect(canvas.accessibilityLabel() == "b.png")

        let renamed = folder.file("c.png")
        try FileManager.default.moveItem(at: b, to: renamed)
        canvas.source = .init(url: renamed, modified: nil)
        #expect(canvas.accessibilityLabel() == "c.png")

        canvas.source = .init()
        #expect(!canvas.isAccessibilityElement())
    }

    // MARK: - Renames

    @Test("A rename is told from a hard link by the listing, without reading the file")
    func renameDecidedFromListing() {
        let old = CanvasView.Source(url: URL(fileURLWithPath: "/nowhere/a.png"), modified: nil, identity: 7)
        let new = CanvasView.Source(url: URL(fileURLWithPath: "/nowhere/b.png"), modified: nil, identity: 7)
        // The old name is no longer listed: a rename
        #expect(new.isSameImage(as: old, listedIdentity: { _ in nil }))
        // The old name holds another file (two names swapped): a rename
        #expect(new.isSameImage(as: old, listedIdentity: { _ in 8 }))
        // The old name still holds the same file: a hard link, another image
        #expect(!new.isSameImage(as: old, listedIdentity: { _ in 7 }))
    }
}
