import Foundation
import Testing
@testable import Arnuo

/// Checking the listed images' contents, images removed from the list, and skipping missing images
@MainActor
@Suite("Folder validation")
struct FolderValidationTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with a.png, b.png (not an image) and c.png
    init() throws {
        folder = try TemporaryFolder()
        try folder.writeImage("a.png")
        try folder.writeText("b.png", "not an image")
        try folder.writeImage("c.png")
        model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
    }

    private var names: [String] { model.files.map(\.lastPathComponent) }

    /// Waits until the condition holds (up to 3 seconds)
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("A listed file that isn't an image is removed from the list in the background, without moving the shown image")
    func unreadableFileIsRemovedInBackground() async throws {
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 }
        #expect(names == ["a.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "a.png")
    }

    @Test("A removed file isn't listed again when the folder is reread, unless it's overwritten")
    func rejectedFileStaysOutUntilOverwritten() async throws {
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 }
        let listing = try #require(ViewerModel.listFolder(folder.url))
        let b = try #require(listing.files.first { $0.lastPathComponent == "b.png" })

        // Reread with the same modification date: stays out
        model.applyFolderListing(listing)
        #expect(names == ["a.png", "c.png"])

        // Overwritten (a new modification date): listed again
        var dates = listing.dates
        dates[b] = (dates[b] ?? Date()).addingTimeInterval(60)
        model.applyFolderListing(FolderListing(files: listing.files, dates: dates, identifiers: listing.identifiers))
        #expect(names == ["a.png", "b.png", "c.png"])
    }

    @Test("A file that replaces an image under the same name and date is checked again, and removed if it can't be read")
    func sameDateReplacementIsChecked() async throws {
        // A whole second, which setting the date on the replacement keeps exactly (finer parts may be rounded)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.file("c.png").path)
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 && model.validatedFiles.count == 2 }
        #expect(model.validatedFiles.count == 2)
        let c = try #require(model.files.first { $0.lastPathComponent == "c.png" })

        // A damaged file (a new file, so a new identifier) takes c.png's place with the same date (e.g. `cp -p`)
        let damaged = folder.url.appendingPathComponent("damaged.tmp")
        try Data("not an image".utf8).write(to: damaged)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: damaged.path)
        _ = try FileManager.default.replaceItemAt(c, withItemAt: damaged)
        let listing = try #require(ViewerModel.listFolder(folder.url))
        #expect(listing.dates[c] == model.modificationDates[c])
        #expect(listing.identifiers[c] != model.fileIdentifiers[c])

        model.applyFolderListing(listing)
        try await waitUntil { model.files.count == 1 }
        #expect(names == ["a.png"])
    }

    @Test("When the shown image and the one before it disappear together, the image after them is shown")
    func showsNextImageAfterBatchRemoval() throws {
        try folder.writeImage("b.png")   // Make b.png an image so all files are listed
        try folder.writeImage("d.png")
        try folder.writeImage("e.png")
        model.open(url: folder.file("c.png"))
        #expect(names == ["a.png", "b.png", "c.png", "d.png", "e.png"])

        // b.png and c.png are deleted at once (e.g. in Finder)
        try FileManager.default.removeItem(at: folder.file("b.png"))
        try FileManager.default.removeItem(at: folder.file("c.png"))
        // (applyFolderListing takes an optional listing; a failed listing shows up in the expectations below)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(names == ["a.png", "d.png", "e.png"])
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("A missing image reached with Previous is skipped to the image before it")
    func skippingMissingImageBackwards() throws {
        try folder.writeImage("b.png")   // Make b.png an image so all three are listed
        try folder.writeImage("d.png")
        model.open(url: folder.file("d.png"))
        #expect(names == ["a.png", "b.png", "c.png", "d.png"])
        model.previous()   // c.png
        model.lastStepDirection = -1
        let c = try #require(model.currentURL)
        model.skipMissing(c)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("A missing image reached with Next is skipped to the image after it")
    func skippingMissingImageForwards() throws {
        try folder.writeImage("b.png")
        model.open(url: folder.file("a.png"))
        model.next()   // b.png
        let b = try #require(model.currentURL)
        model.skipMissing(b)
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }
}
