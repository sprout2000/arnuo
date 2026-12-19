import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Neighboring images (prefetched images and images a two-finger swipe can move to)
@MainActor
@Suite("Neighbors")
struct NeighborTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with three images, a.png, b.png and c.png
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false   // Don't add the test files to Recent Items
        folder.closesBeforeRemoval(model)     // When cleaning up, close the image before removing the folder
    }

    private var currentName: String? { model.currentURL?.lastPathComponent }

    /// The names of the prefetched images (in the order next, previous)
    private var prefetchNames: [String] {
        model.prefetchCandidates().map(\.url.lastPathComponent)
    }

    // MARK: - Prefetched images

    @Test("For the middle image, the next and previous images are prefetched")
    func prefetchNextAndPrevious() {
        model.open(url: folder.file("b.png"))
        #expect(prefetchNames == ["c.png", "a.png"])
    }

    @Test("For the first image only the next is prefetched, and for the last only the previous")
    func prefetchAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(prefetchNames == ["b.png"])
        model.open(url: folder.file("c.png"))
        #expect(prefetchNames == ["b.png"])
    }

    @Test("During a slideshow, the first image is prefetched as the one after the last")
    func prefetchWrapsDuringSlideshow() {
        model.open(url: folder.file("c.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }

        #expect(model.isSlideshowRunning)
        #expect(prefetchNames == ["a.png", "b.png"])
    }

    @Test("Prefetched images carry their modification dates (to reload them when overwritten)")
    func prefetchIncludesModificationDate() throws {
        model.open(url: folder.file("b.png"))
        let candidates = model.prefetchCandidates()
        #expect(candidates.count == 2)
        for candidate in candidates {
            #expect(candidate.modified == model.modificationDates[candidate.url])
        }
    }

    @Test("With only one image, nothing is prefetched")
    func noPrefetchForSingleImage() throws {
        let single = try TemporaryFolder()
        single.closesBeforeRemoval(model)
        let only = try single.writeImage("only.png")
        withExtendedLifetime(single) {   // Don't remove the folder until the checks are done
            model.open(url: only)
            #expect(model.prefetchCandidates().isEmpty)
        }
    }

    @Test("Without an open image, nothing is prefetched")
    func noPrefetchWithoutImage() {
        let empty = ViewerModel()
        #expect(empty.prefetchCandidates().isEmpty)
    }

    // MARK: - Images a two-finger swipe can move to

    @Test("From the middle image, a swipe can move either way")
    func swipeNeighborsInMiddle() {
        model.open(url: folder.file("b.png"))
        #expect(model.neighborForSwipe(1)?.url.lastPathComponent == "c.png")
        #expect(model.neighborForSwipe(-1)?.url.lastPathComponent == "a.png")
    }

    @Test("From the first and last images, a swipe can't move past the end")
    func noSwipeNeighborBeyondEnds() {
        model.open(url: folder.file("a.png"))
        #expect(model.neighborForSwipe(-1) == nil)
        #expect(model.neighborForSwipe(1) != nil)
        model.open(url: folder.file("c.png"))
        #expect(model.neighborForSwipe(1) == nil)
        #expect(model.neighborForSwipe(-1) != nil)
    }

    @Test("Images a swipe can move to carry their rotation")
    func swipeNeighborIncludesRotation() {
        model.open(url: folder.file("c.png"))
        model.rotateRight()
        model.previous()   // To b.png
        #expect(model.neighborForSwipe(1)?.quarterTurns == 1)    // c.png is rotated right once
        #expect(model.neighborForSwipe(-1)?.quarterTurns == 0)   // a.png isn't rotated
    }

    @Test("Images a swipe can move to carry their file identifier")
    func swipeNeighborIncludesIdentity() throws {
        model.open(url: folder.file("b.png"))
        let next = try #require(model.neighborForSwipe(1))
        #expect(next.identity != nil)
        #expect(next.identity == model.fileIdentifiers[next.url])
    }

    @Test("A large SVG's thumbnail is drawn for the swipe preview at the thumbnail size, not its own")
    func swipePreviewDrawsSVGThumbnailSmall() async throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="8000" height="4000"><rect width="8000" height="4000" fill="red"/></svg>"#
        let url = try folder.writeText("large.svg", svg)
        // The thumbnail of an SVG is the NSImage itself, at its own size
        let thumbnail = try #require(await Thumbnailer.thumbnail(for: url))
        #expect(thumbnail.size.width == 8000)
        let bitmap = try #require(CanvasView.thumbnailBitmap(of: thumbnail))
        // Exactly the thumbnail size, whatever the screen's scale (not twice that on Retina)
        #expect(max(bitmap.width, bitmap.height) == Int(Thumbnailer.defaultMaxPixel))
        #expect(bitmap.width > bitmap.height)
    }

    @Test("A photo's thumbnail is used for the swipe preview as it is, not drawn again (keeping its colors)")
    func swipePreviewKeepsBitmapThumbnail() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let photo = try #require(context.makeImage())
        // As Thumbnailer makes it from ImageIO's thumbnail
        let thumbnail = NSImage(cgImage: photo, size: NSSize(width: 300, height: 200))
        #expect(!thumbnail.isVector)
        let bitmap = try #require(CanvasView.thumbnailBitmap(of: thumbnail))
        #expect(bitmap.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test("A swipe preview that finishes late isn't used once the neighbor was overwritten, replaced or turned")
    func latePreviewForChangedNeighborIsDropped() {
        let url = folder.file("c.png")
        let date = Date(timeIntervalSince1970: 1_000)
        var neighbor: (url: URL, modified: Date?, identity: UInt64?, quarterTurns: Int) = (url, date, 7, 0)
        let view = CanvasView()
        view.swipeNeighbor = { _ in neighbor }
        let requested = neighbor
        #expect(view.wantsPreview(of: requested, direction: 1))
        neighbor.modified = date.addingTimeInterval(1)   // Overwritten
        #expect(!view.wantsPreview(of: requested, direction: 1))
        neighbor = (url, date, 8, 0)                     // Replaced with the same date
        #expect(!view.wantsPreview(of: requested, direction: 1))
        neighbor = (url, date, 7, 1)                     // Turned on screen
        #expect(!view.wantsPreview(of: requested, direction: 1))
        neighbor = (folder.file("a.png"), date, 7, 0)    // Another image
        #expect(!view.wantsPreview(of: requested, direction: 1))
    }

    @Test("The swipe preview asks for the same thumbnail as the thumbnail strip, so the strip's is reused")
    func swipePreviewReusesStripThumbnail() async throws {
        model.open(url: folder.file("b.png"))
        let next = try #require(model.neighborForSwipe(1))
        // As the thumbnail strip asks for it, then as the swipe preview does
        let strip = await Thumbnailer.thumbnail(for: next.url, modified: model.modificationDates[next.url],
                                                identity: model.fileIdentifiers[next.url])
        let preview = await Thumbnailer.thumbnail(for: next.url, modified: next.modified, identity: next.identity)
        let made = try #require(strip)
        #expect(preview === made)
    }

    @Test("Swiping moves to the previous or next image")
    func swipeMovesToNeighbor() {
        model.open(url: folder.file("b.png"))
        #expect(model.swipe(1))
        #expect(currentName == "c.png")
        #expect(model.swipe(-1))
        #expect(model.swipe(-1))
        #expect(currentName == "a.png")
    }

    @Test("At an end image, swiping past the end doesn't move")
    func swipeStopsAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(!model.swipe(-1))
        #expect(currentName == "a.png")
    }

    @Test("During a slideshow, swiping doesn't move")
    func noSwipeDuringSlideshow() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }

        #expect(model.neighborForSwipe(1) == nil)
        #expect(model.neighborForSwipe(-1) == nil)
        #expect(!model.swipe(1))
        #expect(currentName == "b.png")
    }
}
