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
