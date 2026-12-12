import Foundation
import Testing
@testable import Arnuo

/// The compare view (shows the images checked in the thumbnail strip side by side)
@MainActor
@Suite("Compare")
struct CompareTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with five images, a.png to e.png, and opens b.png
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png", "d.png", "e.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false   // Don't add the test files to Recent Items
        folder.closesBeforeRemoval(model)     // When cleaning up, close the image before removing the folder
        model.open(url: folder.file("b.png"))
    }

    private func url(_ name: String) -> URL {
        model.files.first { $0.lastPathComponent == name }!
    }

    private var compareNames: [String] { model.compareURLs.map(\.lastPathComponent) }

    // MARK: - Checking and unchecking

    @Test("Checking only the current image doesn't start comparing")
    func currentImageAloneIsNotSelected() {
        model.toggleCompare(url("b.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
    }

    @Test("Checking another image also checks the current one, and shows the two in thumbnail order")
    func selectingAnotherImageAddsCurrentImage() {
        model.toggleCompare(url("d.png"))
        #expect(model.isComparing)
        #expect(compareNames == ["b.png", "d.png"])
    }

    @Test("The images are arranged in thumbnail order, not the order they were checked")
    func compareURLsFollowFileOrder() {
        model.toggleCompare(url("d.png"))
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(compareNames == ["a.png", "b.png", "c.png", "d.png"])
    }

    @Test("Up to four images can be checked, not a fifth")
    func selectionIsLimitedToFour() {
        for name in ["a.png", "c.png", "d.png"] {
            model.toggleCompare(url(name))
        }
        #expect(model.isCompareSelectionFull)
        model.toggleCompare(url("e.png"))
        #expect(model.compareSelection.count == ViewerModel.maxCompareCount)
        #expect(!model.compareSelection.contains(url("e.png")))
    }

    @Test("When unchecking leaves only one, comparing ends and the remaining image is shown")
    func lastRemainingImageIsShown() {
        model.toggleCompare(url("d.png"))   // b.png and d.png
        model.toggleCompare(url("a.png"))   // b.png, d.png and a.png
        model.toggleCompare(url("b.png"))
        #expect(compareNames == ["a.png", "d.png"])
        model.toggleCompare(url("a.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("Esc (end comparing) unchecks all images and returns to the image that was shown")
    func endComparisonClearsSelection() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.endComparison()
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("Pressing Esc after unchecking the shown image shows the leftmost compared image")
    func endComparisonAfterRemovingCurrentImage() {
        model.toggleCompare(url("d.png"))   // b.png and d.png
        model.toggleCompare(url("a.png"))   // b.png, d.png and a.png
        model.toggleCompare(url("b.png"))   // Uncheck b.png, which was shown → a.png and d.png
        model.endComparison()
        #expect(model.compareSelection.isEmpty)
        #expect(model.currentURL?.lastPathComponent == "a.png")
    }

    // MARK: - Clicking thumbnails

    @Test("Without checked images, clicking a thumbnail shows that image")
    func tapShowsImageWithoutSelection() {
        model.thumbnailTapped(3)
        #expect(model.currentURL?.lastPathComponent == "d.png")
        #expect(model.compareSelection.isEmpty)
    }

    @Test("While images are checked, clicking a thumbnail toggles its check")
    func tapTogglesWhileSelecting() {
        model.toggleCompare(url("a.png"))   // b.png and a.png
        model.thumbnailTapped(3)            // Add d.png
        #expect(compareNames == ["a.png", "b.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")   // The shown image doesn't change
        model.thumbnailTapped(0)            // Uncheck a.png
        #expect(compareNames == ["b.png", "d.png"])
    }

    // MARK: - Unavailable while comparing

    @Test("Doesn't move to the previous or next image while comparing")
    func navigationIsDisabledWhileComparing() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(!model.canGoNext)
        #expect(!model.canGoPrevious)
        model.next()
        model.previous()
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.neighborForSwipe(1) == nil)
    }

    @Test("Rotate, Share and Slideshow aren't available while comparing")
    func otherActionsAreDisabledWhileComparing() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.rotateRight()
        #expect(model.currentRotation == 0)
        #expect(model.shareURL == nil)
        model.startSlideshow()
        #expect(!model.isSlideshowRunning)
    }

    @Test("Share becomes available after comparing ends")
    func shareIsAvailableAfterComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.endComparison()
        #expect(model.shareURL == url("b.png"))
    }

    @Test("Opening an image in the same folder while comparing ends the comparison and shows it")
    func openingEndsComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.open(url: folder.file("d.png"))
        #expect(!model.isComparing)
        #expect(model.compareSelection.isEmpty)
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    // MARK: - List changes

    @Test("An image removed from the list is also removed from the comparison")
    func removedImageLeavesComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.removeFromList(url("c.png"))
        #expect(compareNames == ["a.png", "b.png"])
        #expect(model.isComparing)
    }

    @Test("If removing from the list leaves only one, comparing ends and the remaining image is shown")
    func comparisonEndsWhenOneImageRemains() {
        model.toggleCompare(url("a.png"))     // b.png and a.png
        model.removeFromList(url("a.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("Removing several images at once, if the shown image is among them, shows the image at the same position as removing them one by one")
    func removeSeveralFromList() {
        model.removeFromList([url("b.png"), url("c.png"), url("e.png")])   // The shown b.png is removed too
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("If removing several at once leaves only one compared image, comparing ends and that image is shown")
    func removeSeveralWhileComparing() {
        model.toggleCompare(url("e.png"))     // b.png and e.png
        model.removeFromList([url("a.png"), url("b.png")])
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "e.png")
    }

    @Test("If removing the shown image leaves only one, the remaining compared image is shown, not the next image")
    func remainingComparedImageIsShownAfterRemovingCurrent() {
        model.toggleCompare(url("e.png"))     // b.png and e.png
        model.removeFromList(url("b.png"))
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "e.png")   // Not the neighboring c.png
    }

    @Test("Closing the image clears the comparison too")
    func closeClearsComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.close()
        #expect(model.compareSelection.isEmpty)
    }

    // MARK: - Layout

    @Test("Two and three images are in one row, four in 2 × 2")
    func layoutRows() {
        let urls = (1...4).map { URL(fileURLWithPath: "/tmp/\($0).png") }
        #expect(CompareView.rows(of: Array(urls.prefix(2))).map(\.count) == [2])
        #expect(CompareView.rows(of: Array(urls.prefix(3))).map(\.count) == [3])
        #expect(CompareView.rows(of: urls).map(\.count) == [2, 2])
    }
}
