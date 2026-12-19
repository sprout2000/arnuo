import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Opening images, moving to the previous or next one, and removing from the list
@MainActor
@Suite("Navigation")
struct NavigationTests {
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

    @Test("Opening an image lists the images in the same folder and selects the opened one")
    func openListsFolder() {
        #expect(model.open(url: folder.file("b.png")))
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
    }

    @Test("Next and Previous move between images")
    func nextAndPrevious() {
        model.open(url: folder.file("b.png"))
        model.next()
        #expect(currentName == "c.png")
        model.previous()
        model.previous()
        #expect(currentName == "a.png")
    }

    @Test("Next at the last image doesn't wrap to the first")
    func nextStopsAtLastImage() {
        model.open(url: folder.file("c.png"))
        #expect(!model.canGoNext)
        model.next()
        #expect(currentName == "c.png")
    }

    @Test("Previous at the first image doesn't wrap to the last")
    func previousStopsAtFirstImage() {
        model.open(url: folder.file("a.png"))
        #expect(!model.canGoPrevious)
        model.previous()
        #expect(currentName == "a.png")
    }

    @Test("Shows the image chosen in the thumbnail strip")
    func selectShowsImage() {
        model.open(url: folder.file("a.png"))
        model.select(2)
        #expect(currentName == "c.png")
        model.select(99)   // Out of range is ignored
        #expect(currentName == "c.png")
    }

    @Test("In a slideshow, a missing last image is skipped to the first image")
    func slideshowSkipsMissingLastImageToFirst() throws {
        try folder.writeImage("d.png")
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }
        let last = try #require(model.files.last)
        model.index = model.files.count - 1   // As the slideshow's timer moves to the last image
        model.skipMissing(last)
        #expect(currentName == "a.png")
        #expect(!model.files.contains(last))
    }

    @Test("Choosing a thumbnail sets the direction used to skip a missing image")
    func selectSetsDirection() {
        model.open(url: folder.file("b.png"))
        model.previous()
        #expect(model.lastStepDirection == -1)
        model.select(2)
        #expect(model.lastStepDirection == 1)
        model.select(0)
        #expect(model.lastStepDirection == -1)
    }

    @Test("The Exif popover closes when no image is left (e.g. the last one was moved to the Trash or deleted)")
    func emptyListClosesExif() throws {
        model.open(url: folder.file("b.png"))
        model.exifShownChanged(true)
        var requests = model.exifCloseRequest
        // Removing all but the last image keeps it open (another image is shown)
        let b = try #require(model.currentURL)
        model.removeFromList(model.files.filter { $0 != b })
        #expect(model.files == [b])
        #expect(model.exifCloseRequest == requests)
        // Removing the last one closes it
        model.removeFromList(b)
        #expect(model.currentURL == nil)
        #expect(model.exifCloseRequest == requests + 1)
        // Also when the window's image is closed
        model.open(url: folder.file("b.png"))
        model.exifShownChanged(true)
        requests = model.exifCloseRequest
        model.close()
        #expect(model.exifCloseRequest == requests + 1)
    }

    @Test("Moving to another image closes the Exif popover")
    func movingClosesExif() {
        model.open(url: folder.file("b.png"))
        model.exifShownChanged(true)
        var requests = model.exifCloseRequest
        model.next()
        #expect(model.exifCloseRequest == requests + 1)
        requests = model.exifCloseRequest
        model.previous()
        #expect(model.exifCloseRequest == requests + 1)
        requests = model.exifCloseRequest
        model.select(0)
        #expect(model.exifCloseRequest == requests + 1)
        requests = model.exifCloseRequest
        #expect(model.swipe(1))
        #expect(model.exifCloseRequest == requests + 1)
        model.select(0)

        // Not when the image stays the same (at the ends, or choosing the shown image)
        requests = model.exifCloseRequest
        model.previous()
        model.select(0)
        #expect(model.exifCloseRequest == requests)

        // Not when the popover is closed
        model.exifShownChanged(false)
        model.next()
        #expect(model.exifCloseRequest == requests)
    }

    @Test("First and Last move to the ends of the list")
    func firstAndLast() {
        model.open(url: folder.file("b.png"))
        model.last()
        #expect(currentName == "c.png")
        model.first()
        #expect(currentName == "a.png")
    }

    @Test("A missing first image is skipped forward, and a missing last image backward")
    func firstAndLastSkipMissingInward() throws {
        try folder.writeImage("d.png")
        model.open(url: folder.file("b.png"))

        let firstURL = try #require(model.files.first)
        model.first()
        #expect(model.lastStepDirection == 1)
        model.skipMissing(firstURL)   // As the canvas does when the image it was asked for is gone
        #expect(currentName == "b.png")

        let lastURL = try #require(model.files.last)
        model.last()
        #expect(model.lastStepDirection == -1)
        model.skipMissing(lastURL)
        #expect(currentName == "c.png")
    }

    @Test("During a slideshow, Next, Previous, First, Last and choosing thumbnails don't work")
    func navigationIsDisabledDuringSlideshow() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }
        #expect(model.isSlideshowRunning)

        model.next()
        model.previous()
        model.first()
        model.last()
        model.select(0)
        #expect(currentName == "b.png")
    }

    @Test("With only one image, the slideshow doesn't start")
    func slideshowNeedsTwoImages() throws {
        let single = try TemporaryFolder()
        single.closesBeforeRemoval(model)
        let url = try single.writeImage("only.png")
        withExtendedLifetime(single) {   // Don't remove the folder until the checks are done
            model.open(url: url)
            model.startSlideshow()
            #expect(!model.isSlideshowRunning)
        }
    }

    // MARK: - Removing from the list

    @Test("Removing an image before the shown one doesn't change the shown image")
    func removeBeforeCurrent() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[0])
        #expect(model.files.map(\.lastPathComponent) == ["b.png", "c.png"])
        #expect(currentName == "b.png")
    }

    @Test("Removing an image after the shown one doesn't change the shown image")
    func removeAfterCurrent() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[2])
        #expect(currentName == "b.png")
    }

    @Test("Removing the shown image shows the next one")
    func removeCurrentShowsNext() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[1])
        #expect(currentName == "c.png")
    }

    @Test("Removing the shown last image shows the one before it")
    func removeLastShowsPrevious() {
        model.open(url: folder.file("c.png"))
        model.removeFromList(model.files[2])
        #expect(currentName == "b.png")
    }

    @Test("Removing all images shows nothing")
    func removeAll() {
        model.open(url: folder.file("a.png"))
        for url in model.files {
            model.removeFromList(url)
        }
        #expect(model.files.isEmpty)
        #expect(model.currentURL == nil)
    }

    @Test("Prefetching doesn't crash even if the shown index is out of the list's range")
    func prefetchWithStaleIndex() {
        model.open(url: folder.file("b.png"))
        model.index = 99
        #expect(model.prefetchCandidates().isEmpty)
    }

    @Test("The slideshow waits for an image that's still loading, and moves on once it has appeared")
    func slideshowWaitsForLoadingImage() async throws {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }
        // A canvas still loading the image the slideshow moved to (a slow volume, or a large file)
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.onImageShown = { [weak model] in model?.slideshowImageDidAppear() }
        canvas.source = .init(url: try #require(model.currentURL), modified: nil)
        #expect(canvas.isLoadingImage)

        // Its time comes: it waits instead of moving on and throwing the loading image away
        model.slideshowTick()
        #expect(currentName == "a.png")
        #expect(model.slideshowWaitsForImage)

        // The image appears: the wait ends, and the next time moves on
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(canvas.hasImage)
        #expect(!model.slideshowWaitsForImage)
        model.slideshowTick()
        #expect(currentName == "b.png")
    }
    @Test("An image the slideshow moved to gets the full interval from when it appears, not from the tick")
    func slideshowCountsFromAppearance() async throws {
        model.open(url: folder.file("a.png"))
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.onImageShown = { [weak model] in model?.slideshowImageDidAppear() }
        canvas.source = .init(url: try #require(model.currentURL), modified: nil)
        for _ in 0..<250 where canvas.isLoadingImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        model.startSlideshow()
        defer { model.stopSlideshow() }

        // Its time comes and it moves on; the next image takes a while to start loading (a slow volume)
        let tick = Date()
        model.slideshowTick()
        #expect(currentName == "b.png")
        #expect(model.slideshowWaitsForImage)
        try await Task.sleep(for: .milliseconds(600))
        canvas.source = .init(url: try #require(model.currentURL), modified: nil)
        for _ in 0..<250 where canvas.isLoadingImage {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Once it appears, its whole interval starts then
        #expect(!model.slideshowWaitsForImage)
        let fireDate = try #require(model.slideshowTimer?.fireDate)
        #expect(fireDate.timeIntervalSince(tick) > model.slideshowInterval + 0.5)
    }

    @Test("Print does nothing during a slideshow (the slideshow would move on while the image is prepared)")
    func noPrintDuringSlideshow() {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }
        model.printCurrent()
        #expect(!model.isPreparingPrint)
    }

    @Test("A slideshow about to start isn't begun behind an open sheet, and the button works again afterwards")
    func startingSlideshowDroppedBehindSheet() async throws {
        model.open(url: folder.file("a.png"))
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.source = .init(url: try #require(model.currentURL), modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(canvas.hasImage)
        canvas.zoom(by: 2, animated: false)
        defer { model.stopSlideshow() }

        // Zoomed in: the start waits for the zoom to return, and a sheet is opened meanwhile
        model.toggleSlideshow()
        #expect(model.isSlideshowStarting)
        model.showResize = true
        try await Task.sleep(for: .milliseconds(500))
        #expect(!model.isSlideshowRunning)
        #expect(!model.isSlideshowStarting)

        // Once the sheet is closed, the button starts the slideshow
        model.showResize = false
        model.toggleSlideshow()
        #expect(model.isSlideshowRunning)
    }

    @Test("Zoomed in, the slideshow starts once the zoom has returned")
    func zoomedSlideshowStartsAfterWait() async throws {
        model.open(url: folder.file("a.png"))
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.source = .init(url: try #require(model.currentURL), modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        canvas.zoom(by: 2, animated: false)
        defer { model.stopSlideshow() }

        model.toggleSlideshow()
        #expect(model.isSlideshowStarting)
        #expect(!model.isSlideshowRunning)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!model.isSlideshowStarting)
        #expect(model.isSlideshowRunning)
    }

    @Test("Asking for Resize Image or Recognize Text calls off a slideshow about to start")
    func panelsCallOffStartingSlideshow() {
        model.open(url: folder.file("a.png"))
        model.isSlideshowStarting = true
        model.showResize = true
        #expect(!model.isSlideshowStarting)
        model.showResize = false

        model.isSlideshowStarting = true
        model.recognizeTextInCurrentImage()
        #expect(!model.isSlideshowStarting)
        model.textRecognitionTarget = nil
    }

    @Test("Print does nothing while a slideshow is about to start (returning from zoom first)")
    func noPrintWhileSlideshowStarts() {
        model.open(url: folder.file("a.png"))
        model.isSlideshowStarting = true
        defer { model.stopSlideshow() }
        model.printCurrent()
        #expect(!model.isPreparingPrint)
    }
}
