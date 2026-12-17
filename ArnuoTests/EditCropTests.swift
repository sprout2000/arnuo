import AppKit
import CoreImage
import ImageIO
import Testing
@testable import Arnuo

/// Crop & Rotate in the editor: aspect ratios and the frame handles
@Suite("Edit crop")
struct EditCropTests {
    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.0001 && abs(a.minY - b.minY) < 0.0001
            && abs(a.width - b.width) < 0.0001 && abs(a.height - b.height) < 0.0001
    }

    private let minimum = EditRenderer.minimumCropSize

    // MARK: - Handles (free aspect ratio)

    @Test("Dragging the bottom right handle resizes without moving the top left")
    func dragBottomRight() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.1, dy: 0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
    }

    @Test("Doesn't extend outside the image")
    func dragStaysInsideImage() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: true, bottom: false,
                                              dx: -0.5, dy: -0.5, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.7, height: 0.7)))
    }

    @Test("Shrinking past the opposite edge stops at the minimum size")
    func dragKeepsMinimumSize() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: false, bottom: false,
                                              dx: 0.9, dy: 0, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(abs(result.width - minimum) < 0.0001)
        #expect(abs(result.maxX - 0.7) < 0.0001)
    }

    @Test("An edge handle moves only that edge")
    func dragEdgeOnly() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: false, top: true, bottom: false,
                                              dx: 0.3, dy: -0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)))
    }

    // MARK: - Handles (fixed aspect ratio)

    @Test("With an aspect ratio, dragging a corner keeps the ratio")
    func dragKeepsRatio() {
        // Crop a landscape (2:1) image to a square. In relative terms, width ÷ height is 0.5
        let start = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: -0.1, dy: 0, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.4, height: 0.8)))
    }

    @Test("With an aspect ratio, dragging a corner straight down or up also resizes")
    func dragWithRatioFollowsVerticalMovement() {
        // A square crop on a square image
        let start = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        let down = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                            dx: 0, dy: 0.2, ratio: 1, imageAspect: 1, minimum: minimum)
        #expect(isClose(down, CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
        let up = EditRenderer.resizedCrop(start, left: true, right: false, top: true, bottom: false,
                                          dx: 0.02, dy: 0.1, ratio: 1, imageAspect: 1, minimum: minimum)
        #expect(isClose(up, CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3)))
    }

    @Test("With an aspect ratio, stops before extending outside the image")
    func dragWithRatioStaysInside() {
        let start = CGRect(x: 0.5, y: 0, width: 0.25, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.5, dy: 0.5, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(result.maxX <= 1.0001 && result.maxY <= 1.0001)
        #expect(abs(result.width / result.height - 0.5) < 0.0001)
        #expect(result.minX == 0.5 && result.minY == 0)
    }

    @Test("With an aspect ratio, neither the width nor the height gets smaller than the minimum")
    func dragWithRatioKeepsMinimum() {
        // 16:9 on a square image: the height is the shorter side
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5 * 9 / 16)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: -1, dy: -1, ratio: 16.0 / 9.0, imageAspect: 1, minimum: minimum)
        #expect(result.height >= minimum - 0.0001)
        #expect(result.width >= minimum - 0.0001)
        #expect(abs(result.width / result.height - 16.0 / 9.0) < 0.0001)
        #expect(result.minX == 0.2 && result.minY == 0.2)
    }

    // MARK: - Choosing the aspect ratio (editing state)

    @Test("Choosing an aspect ratio makes the largest crop with that ratio, and it can be switched to portrait")
    @MainActor
    func chooseAspectRatios() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("wide.png", width: 400, height: 200), quarterTurns: 0)
        try await waitForPreview(session)

        session.setAspect(.square)
        #expect(isClose(session.settings.crop, CGRect(x: 0.25, y: 0, width: 0.5, height: 1)))

        session.setAspect(.fourThree)
        #expect(isClose(session.settings.crop, CGRect(x: 1.0 / 6.0, y: 0, width: 2.0 / 3.0, height: 1)))

        session.togglePortrait()   // 3:4
        #expect(isClose(session.settings.crop, CGRect(x: 0.3125, y: 0, width: 0.375, height: 1)))

        // Rotating resets the crop to the whole image and refits the chosen ratio (portrait 3:4). The image becomes portrait (1:2)
        session.rotate(by: 1)
        #expect(isClose(session.settings.crop, CGRect(x: 0, y: 1.0 / 6.0, width: 1, height: 2.0 / 3.0)))

        // Switching to free keeps the crop as is
        let before = session.settings.crop
        session.setAspect(.free)
        #expect(session.settings.crop == before)
        #expect(session.currentCropRatio == nil)
    }

    @Test("A square crop of a very wide image is saved square (the ratio comes from the original's size, not the preview's)")
    @MainActor
    func squareCropOfPanoramaIsSquare() async throws {
        let folder = try TemporaryFolder()
        // Its preview is 2048×68 (68.27 rounded), which is wider than 30:1: a square worked out from it was saved 998×1000
        let url = try folder.writeImage("panorama.png", width: 30000, height: 1000)
        let session = EditSession(url: url, quarterTurns: 0)
        try await waitForPreview(session)

        session.setAspect(.square)
        let destination = folder.file("square.png")
        #expect(EditRenderer.export(from: url, settings: session.settings, to: destination, format: .png, previewMask: nil))
        let saved = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(saved, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1000)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 1000)
    }

    @Test("A crop moved off whole pixels keeps its size (its edges aren't both rounded outward)")
    func movedCropKeepsSize() {
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        // A square moved sideways: 54.92…354.92 pixels across (rounding both edges outward made it 301 wide)
        let square = EditRenderer.cropped(image, to: CGRect(x: 0.1373, y: 0, width: 0.75, height: 1))
        #expect(square.extent.size == CGSize(width: 300, height: 300))
        // Moved sideways and down: 54.92…254.92 × 119.3…269.3 pixels
        let moved = EditRenderer.cropped(image, to: CGRect(x: 0.1373, y: 0.10233, width: 0.5, height: 0.5))
        #expect(moved.extent.size == CGSize(width: 200, height: 150))
        // A crop whose position rounds past the right edge is moved back inside, not made smaller
        let edge = EditRenderer.cropped(image, to: CGRect(x: 0.50125, y: 0, width: 0.49875, height: 1))
        #expect(edge.extent.size == CGSize(width: 200, height: 300))
    }

    @Test("A crop under half a pixel on a tiny image still crops, to one pixel")
    func tinyCropKeepsOnePixel() {
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let result = EditRenderer.cropped(image, to: CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.05))
        #expect(result.extent.size == CGSize(width: 1, height: 1))
    }

    @Test("Original crops a portrait image in portrait, and follows the image when it's rotated")
    @MainActor
    func originalAspectFollowsImage() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("tall.png", width: 200, height: 400), quarterTurns: 0)
        try await waitForPreview(session)

        session.setAspect(.original)
        #expect(isClose(session.settings.crop, CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(isClose(CGRect(x: 0, y: 0, width: session.currentCropRatio ?? 0, height: 1),
                        CGRect(x: 0, y: 0, width: 0.5, height: 1)))

        // Rotated to landscape: still the whole image, now with the landscape ratio
        session.rotate(by: 1)
        #expect(isClose(session.settings.crop, CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(isClose(CGRect(x: 0, y: 0, width: session.currentCropRatio ?? 0, height: 1),
                        CGRect(x: 0, y: 0, width: 2, height: 1)))
    }

    /// The middle of the red pixels, relative to the image (origin at the top left)
    private func redCenter(in image: CIImage) throws -> CGPoint {
        let cg = try #require(CIContext().createCGImage(image, from: image.extent))
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var sum = CGPoint.zero
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] > 128 && pixels[i + 1] < 64 {
            sum.x += CGFloat((i / 4) % width) + 0.5
            sum.y += CGFloat((i / 4) / width) + 0.5   // Rows in memory start at the top
            count += 1
        }
        try #require(count > 0)
        return CGPoint(x: sum.x / CGFloat(count) / CGFloat(width), y: sum.y / CGFloat(count) / CGFloat(height))
    }

    @Test("Markup strokes stay on the same part of the image when the straightening changes")
    @MainActor
    func strokesFollowStraightening() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("wide.png", width: 400, height: 200), quarterTurns: 0)
        try await waitForPreview(session)
        // An image of the same shape, with a red square away from the middle
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 110, y: 120, width: 12, height: 12))
        let image = CIImage(cgImage: try #require(context.makeImage()))

        session.setStraighten(5)
        let before = try redCenter(in: EditRenderer.geometry(image, session.settings))
        session.settings.strokes = [MarkupStroke(tool: .pen, color: RGBColor(red: 1, green: 0, blue: 0),
                                                 width: 0.01, points: [before])]
        for angle in [20.0, -12.5, 0] {
            session.setStraighten(angle)
            let expected = try redCenter(in: EditRenderer.geometry(image, session.settings))
            let point = try #require(session.settings.strokes.first?.points.first)
            #expect(abs(point.x - expected.x) < 0.01 && abs(point.y - expected.y) < 0.02, "at \(angle)°")
        }
    }

    // MARK: - Background thumbnails

    @Test("Preparing background thumbnails makes at least As Is (and the others if people or objects are found)")
    @MainActor
    func backgroundThumbnails() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        // Even if requested before the image loads, they're made once it loads
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 where session.backgroundThumbnails[.none] == nil || session.subjectState == .detecting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.backgroundThumbnails[.none] != nil)
        #expect(session.subjectState == .ready || session.subjectState == .notFound)
        #expect(session.settings.background == .none)   // Making thumbnails doesn't change the edits
    }

    @Test("Background thumbnails are made from the cropped area (the same shape as the shown image)")
    @MainActor
    func backgroundThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 portrait
        session.tab = .background
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.backgroundThumbnails[.none], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.backgroundThumbnails[.none])
        #expect(thumbnail.height > thumbnail.width)
    }

    @Test("Filter thumbnails are made from the cropped area too")
    @MainActor
    func filterThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 portrait
        session.tab = .filter
        session.scheduleFilterThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.filterThumbnails[.mono], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.filterThumbnails[.mono])
        #expect(thumbnail.height > thumbnail.width)
    }
}
