import AppKit
import Combine
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// States such as on-screen rotation, whether navigation is possible, the thumbnail strip, the slideshow and closing
@MainActor
@Suite("Viewer state")
struct ViewerStateTests {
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

    // MARK: - Rotation

    @Test("Rotating right adds 1 each time and returns to the start after 4")
    func rotateRightCycles() {
        model.open(url: folder.file("a.png"))
        #expect(model.currentRotation == 0)
        for expected in [1, 2, 3, 0] {
            model.rotateRight()
            #expect(model.currentRotation == expected)
        }
    }

    @Test("Saving over the shown image resets its on-screen rotation (the saved file is already rotated)")
    func savingOverImageResetsRotation() throws {
        model.open(url: folder.file("a.png"))
        model.rotateRight()
        let a = try #require(model.currentURL)
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        model.rotations[b] = 2

        model.didSave(to: folder.file("a.png"))
        #expect(model.rotation(of: a) == 0)
        #expect(model.rotation(of: b) == 2)   // Other images keep their rotation

        model.didSave(to: folder.file("other.png"))
        #expect(model.rotation(of: b) == 2)
    }

    @Test("Saving over the shown image with its name in other letter case resets its rotation too (case-insensitive volumes)")
    func savingOverImageInOtherCaseResetsRotation() throws {
        // Only on a case-insensitive volume (the default on macOS), where A.PNG is the same file as a.png
        guard FileManager.default.fileExists(atPath: folder.file("A.PNG").path) else { return }
        model.open(url: folder.file("a.png"))
        model.rotateRight()
        let a = try #require(model.currentURL)
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        model.rotations[b] = 2

        model.didSave(to: folder.file("A.PNG"))
        #expect(model.rotation(of: a) == 0)
        #expect(model.rotation(of: b) == 2)
    }

    @Test("Turns made while the image was being saved over itself are kept; only the saved turns are taken off")
    func rotationDuringSaveIsKept() throws {
        model.open(url: folder.file("a.png"))
        let a = try #require(model.currentURL)
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        model.rotateRight()                  // Saved with one turn
        model.rotateRight()                  // Rotated once more while the file was being written
        model.rotations[b] = 2
        model.didSave(to: folder.file("a.png"), from: a, savedTurns: 1)
        #expect(model.rotation(of: a) == 1)  // The file has one turn; one more is still shown on top of it

        // Saved with all its turns: nothing is left
        model.didSave(to: folder.file("a.png"), from: a, savedTurns: 1)
        #expect(model.rotation(of: a) == 0)

        // a.png saved over b.png: b.png now holds a.png's image, so its own rotation goes
        model.rotateRight()
        model.didSave(to: b, from: a, savedTurns: 1)
        #expect(model.rotation(of: b) == 0)
        #expect(model.rotation(of: a) == 1)
    }

    @Test("Saving over the shown image takes the saved file's date and identifier at once, so it loads with the rotation reset")
    func savingOverImageUpdatesItsFile() throws {
        model.open(url: folder.file("a.png"))
        let a = try #require(model.currentURL)
        let before = (model.modificationDates[a], model.fileIdentifiers[a])
        model.rotateRight()

        // As Save As writes: a new file is swapped in under the name (no folder reread yet)
        let written = try folder.writeImage(".saving.png", width: 20, height: 40)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: written.path)
        _ = try FileManager.default.replaceItemAt(folder.file("a.png"), withItemAt: written)
        model.didSave(to: folder.file("a.png"), from: a, savedTurns: 1)

        #expect(model.rotation(of: a) == 0)
        #expect(model.modificationDates[a] != before.0)
        #expect(model.fileIdentifiers[a] != before.1)
        #expect(model.fileIdentifiers[a] == ViewerModel.fileIdentifier(of: a))
        // The image shown is now the saved file (the canvas loads it, rather than turning the old one back)
        let shown = CanvasView.Source(url: a, modified: model.modificationDates[a], identity: model.fileIdentifiers[a])
        #expect(!shown.isSameImage(as: CanvasView.Source(url: a, modified: before.0, identity: before.1),
                                   listedIdentity: { model.fileIdentifiers[$0] }))
    }

    @Test("Saving over an image opened through a symbolic link records the date a folder reread would (the target's)")
    func savingOverLinkedImageRecordsTargetDate() throws {
        try FileManager.default.createSymbolicLink(at: folder.file("link.png"), withDestinationURL: folder.file("a.png"))
        model.open(url: folder.file("link.png"))
        let link = try #require(model.currentURL)
        model.rotateRight()

        // The file the link points to is saved over
        let written = try folder.writeImage(".saving.png", width: 20, height: 40)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: written.path)
        _ = try FileManager.default.replaceItemAt(folder.file("a.png"), withItemAt: written)
        model.didSave(to: folder.file("a.png"), from: link, savedTurns: 1)

        let reread = try #require(ViewerModel.listFolder(folder.url, includingLinks: ["link.png"]))
        #expect(model.modificationDates[link] != nil)
        #expect(model.modificationDates[link] == reread.dates[link])
        #expect(model.fileIdentifiers[link] == reread.identifiers[link])
        #expect(model.rotation(of: link) == 0)
    }

    @Test("Rotations are remembered within a folder, and forgotten when another folder is opened")
    func rotationsAreForgottenInAnotherFolder() throws {
        model.open(url: folder.file("a.png"))
        model.rotateRight()
        // Another image in the same folder and back: kept
        model.open(url: folder.file("b.png"))
        model.open(url: folder.file("a.png"))
        #expect(model.currentRotation == 1)

        // Another folder (whose list doesn't change meanwhile) and back: forgotten
        let other = try TemporaryFolder()
        other.closesBeforeRemoval(model)
        try other.writeImage("x.png")
        model.open(url: other.file("x.png"))
        #expect(model.rotations.isEmpty)
        model.open(url: folder.file("a.png"))
        #expect(model.currentRotation == 0)
    }

    @Test("Rotating left goes from 0 to 3")
    func rotateLeftWraps() {
        model.open(url: folder.file("a.png"))
        model.rotateLeft()
        #expect(model.currentRotation == 3)
        model.rotateRight()
        #expect(model.currentRotation == 0)
    }

    @Test("Each image's rotation is remembered and restored when coming back")
    func rotationIsPerImage() {
        model.open(url: folder.file("a.png"))
        model.rotateRight()
        model.next()
        #expect(model.currentRotation == 0)   // b.png isn't rotated
        model.rotateLeft()
        model.previous()
        #expect(model.currentRotation == 1)   // a.png is rotated right once
        model.next()
        #expect(model.currentRotation == 3)   // b.png is rotated left once
    }

    @Test("Without an open image, rotating does nothing")
    func rotateWithoutImage() {
        let empty = ViewerModel()
        empty.rotateRight()
        #expect(empty.currentRotation == 0)
    }

    // MARK: - Whether navigation is possible

    @Test("Can't move to the previous image at the first image, or to the next at the last")
    func canGoAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(!model.canGoPrevious)
        #expect(model.canGoNext)
        model.next()
        #expect(model.canGoPrevious)
        #expect(model.canGoNext)
        model.next()
        #expect(model.canGoPrevious)
        #expect(!model.canGoNext)
    }

    @Test("Without an open image, can't move either way")
    func cannotGoWithoutImage() {
        let empty = ViewerModel()
        #expect(!empty.canGoNext)
        #expect(!empty.canGoPrevious)
    }

    // MARK: - Thumbnail strip

    @Test("The thumbnail strip can be shown and hidden")
    func toggleThumbnails() {
        model.open(url: folder.file("a.png"))
        let initial = model.showThumbnails
        model.toggleThumbnails()
        #expect(model.showThumbnails == !initial)
        model.toggleThumbnails()
        #expect(model.showThumbnails == initial)
    }

    @Test("Without an open image, the thumbnail strip can't be shown")
    func noThumbnailsWithoutImage() {
        let empty = ViewerModel()
        empty.toggleThumbnails()
        #expect(!empty.showThumbnails)
    }

    @Test("During a slideshow, the thumbnail strip can't be shown or hidden")
    func noThumbnailToggleDuringSlideshow() {
        model.open(url: folder.file("a.png"))
        let initial = model.showThumbnails
        model.startSlideshow()
        defer { model.stopSlideshow() }

        model.toggleThumbnails()
        #expect(model.showThumbnails == initial)
    }

    @Test("Removing all listed images hides the thumbnail strip too")
    func thumbnailsHideWhenListIsEmpty() {
        model.open(url: folder.file("a.png"))
        if !model.showThumbnails { model.toggleThumbnails() }
        for url in model.files { model.removeFromList(url) }
        #expect(!model.showThumbnails)
    }

    // MARK: - Slideshow

    @Test("A slideshow can be started and stopped")
    func startAndStopSlideshow() {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        #expect(model.isSlideshowRunning)
        model.stopSlideshow()
        #expect(!model.isSlideshowRunning)
    }

    @Test("If only one image is left during a slideshow, it stops")
    func slideshowStopsWithSingleImage() {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        model.removeFromList(folder.fileInList("b.png", of: model))
        #expect(model.isSlideshowRunning)    // Still two images
        model.removeFromList(folder.fileInList("c.png", of: model))
        #expect(!model.isSlideshowRunning)   // Down to one, so it stops
    }

    // MARK: - Opening and closing

    @Test("Opening an image remembers the listed images' modification dates")
    func openRecordsModificationDates() {
        model.open(url: folder.file("b.png"))
        #expect(model.modificationDates.count == 3)
        for url in model.files {
            #expect(model.modificationDates[url] != nil)
        }
    }

    @Test("Opening an image in another folder switches the list to that folder")
    func openAnotherFolderReplacesList() throws {
        let other = try TemporaryFolder()
        other.closesBeforeRemoval(model)
        let x = try other.writeImage("x.png")
        try other.writeImage("y.png")
        model.open(url: folder.file("a.png"))

        withExtendedLifetime(other) {   // Don't remove the folder until the checks are done
            model.open(url: x)
            #expect(model.files.map(\.lastPathComponent) == ["x.png", "y.png"])
            #expect(currentName == "x.png")
        }
    }

    @Test("Closing clears the list and the shown image, and stops the slideshow")
    func closeResetsEverything() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        model.close()
        #expect(model.files.isEmpty)
        #expect(model.currentURL == nil)
        #expect(model.modificationDates.isEmpty)
        #expect(!model.isSlideshowRunning)
    }

    // MARK: - Zoom state

    @Test("Only what changed is updated in the zoom state")
    func zoomStateUpdates() {
        let zoom = ZoomState()
        zoom.update(scale: 0.5, minScale: 0.25, maxScale: 4)
        #expect(zoom.scale == 0.5)
        #expect(zoom.minScale == 0.25)
        #expect(zoom.maxScale == 4)
    }

    @Test("The zoom percentage is truncated, as the toolbar, the full screen display and VoiceOver all give it",
          arguments: [(0.666, 66), (0.999, 99), (0.29, 29), (1, 100), (4, 400)])
    func zoomPercentIsTruncated(scale: Double, expected: Int) {
        let zoom = ZoomState()
        zoom.update(scale: scale, minScale: 0.1, maxScale: 4)
        #expect(zoom.percent == expected)
    }

    @Test("Each zoom action increases the count, even if the scale doesn't change")
    func userZoomCountIncrements() {
        let zoom = ZoomState()
        #expect(zoom.userZoomCount == 0)
        zoom.noteUserZoom()
        zoom.noteUserZoom()
        #expect(zoom.userZoomCount == 2)
        #expect(zoom.scale == 1)   // The scale doesn't change
    }

    @Test("A sheet ending on the image window updates the views, so menu items disabled during an alert are enabled again")
    func sheetEndUpdatesViews() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        model.viewerWindow = window
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }

        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes >= 1)

        // Another window's sheets don't matter, and the old window isn't observed after the image window changes
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                             styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        model.viewerWindow = other
        changes = 0
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes == 0)
        model.viewerWindow = nil
    }

    @Test("A sheet opening on the image window calls off a slideshow about to start, so it doesn't begin behind the sheet")
    func sheetCancelsStartingSlideshow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        model.viewerWindow = window
        defer { model.viewerWindow = nil }
        model.isSlideshowStarting = true
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
        #expect(!model.isSlideshowStarting)
        #expect(!model.isSlideshowRunning)
    }
}

private extension TemporaryFolder {
    /// The URLs in the list (they may be written differently from file(_:), such as /private/var/…)
    @MainActor
    func fileInList(_ name: String, of model: ViewerModel) -> URL {
        model.files.first { $0.lastPathComponent == name } ?? file(name)
    }
}
