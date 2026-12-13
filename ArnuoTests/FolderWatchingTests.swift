import Foundation
import Combine
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Watching the shown folder (files added, removed or overwritten)
@MainActor
@Suite("Folder watching")
struct FolderWatchingTests {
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

    private var names: [String] { model.files.map(\.lastPathComponent) }
    private var currentName: String? { model.currentURL?.lastPathComponent }

    /// Waits until the folder watcher notices the change and the condition holds (up to 3 seconds)
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("When the folder is deleted and made again, opening an image there watches the new folder")
    func watchesRecreatedFolder() async throws {
        model.open(url: folder.file("a.png"))
        #expect(model.isWatchingFolder(folder.url))

        // Delete the folder and make it again at the same place (like ejecting a card and inserting it again)
        try FileManager.default.removeItem(at: folder.url)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeImage("a.png")
        try folder.writeImage("b.png")
        #expect(!model.isWatchingFolder(folder.url))

        // b.png, since opening the same file again within 1 second is ignored
        model.open(url: folder.file("b.png"))
        #expect(model.isWatchingFolder(folder.url))
        // Changes in the new folder are noticed
        try folder.writeImage("c.png")
        try await waitUntil { names.count == 3 }
        #expect(names == ["a.png", "b.png", "c.png"])
    }

    @Test("An image added to the folder joins the list (in name order)")
    func addedImageAppears() async throws {
        model.open(url: folder.file("b.png"))
        try folder.writeImage("ab.png")
        try await waitUntil { names.count == 4 }

        #expect(names == ["a.png", "ab.png", "b.png", "c.png"])
        #expect(currentName == "b.png")   // The shown image doesn't change
    }

    @Test("Files other than images added to the folder don't join the list")
    func addedNonImageIsIgnored() async throws {
        model.open(url: folder.file("b.png"))
        try folder.writeText("note.txt", "memo")
        try folder.writeImage("d.png")   // Also add an image, to confirm the watcher ran
        try await waitUntil { names.count == 4 }

        #expect(names == ["a.png", "b.png", "c.png", "d.png"])
    }

    @Test("An image that isn't shown is removed from the list silently when it disappears")
    func removedOtherImageDisappears() async throws {
        model.open(url: folder.file("b.png"))
        try FileManager.default.removeItem(at: folder.file("c.png"))
        try await waitUntil { names.count == 2 }

        #expect(names == ["a.png", "b.png"])
        #expect(currentName == "b.png")
    }

    @Test("When the shown image disappears, the next image is shown")
    func removedCurrentImageShowsNext() async throws {
        model.open(url: folder.file("b.png"))
        try FileManager.default.removeItem(at: folder.file("b.png"))
        try await waitUntil { names.count == 2 }

        #expect(names == ["a.png", "c.png"])
        #expect(currentName == "c.png")
    }

    @Test("When an image is overwritten, its modification date is updated (so its thumbnail is remade)")
    func overwrittenImageUpdatesDate() async throws {
        model.open(url: folder.file("a.png"))
        let url = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        let before = try #require(model.modificationDates[url])

        // Wait a moment before overwriting, so the modification date clearly changes
        try await Task.sleep(for: .milliseconds(1100))
        try folder.writeImage("b.png", width: 30, height: 30)
        try await waitUntil { (model.modificationDates[url] ?? before) > before }

        let after = try #require(model.modificationDates[url])
        #expect(after > before)
        #expect(names == ["a.png", "b.png", "c.png"])   // The list is unchanged
    }

    @Test("An image overwritten in place (which doesn't change the folder) is noticed when the folder is reread on activation")
    func inPlaceOverwriteIsNoticedOnRefresh() async throws {
        model.open(url: folder.file("a.png"))
        let url = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        let before = try #require(model.modificationDates[url])

        // Write into the same file (not a new file swapped in), and move its modification date forward
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        let later = before.addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)

        model.refreshFolder()   // What Arnuo does when it becomes the active app
        try await waitUntil { (model.modificationDates[url] ?? before) > before }
        #expect((model.modificationDates[url] ?? before) > before)
    }

    @Test("When the folder can't be read, missing images are checked in the background and removed")
    func unreadableFolderRemovesMissingInBackground() async throws {
        model.open(url: folder.file("a.png"))
        try FileManager.default.removeItem(at: folder.file("b.png"))
        model.applyFolderListing(nil)
        // Not checked on the main thread (a disconnected network folder could keep it waiting)
        #expect(names == ["a.png", "b.png", "c.png"])
        try await waitUntil { names == ["a.png", "c.png"] }
        #expect(names == ["a.png", "c.png"])
        #expect(currentName == "a.png")
    }

    // MARK: - When the whole folder is gone (e.g. its disk is ejected)

    /// Makes a folder named album with a.png to e.png, and opens c.png
    private func openAlbum() throws -> URL {
        let album = try folder.makeFolder("album")
        for name in ["a.png", "b.png", "c.png", "d.png", "e.png"] {
            try folder.writeImage("album/\(name)")
        }
        model.open(url: album.appendingPathComponent("c.png"))
        return album
    }

    @Test("When the whole folder is gone, the list is emptied at once")
    func folderRemovedClearsList() async throws {
        let album = try openAlbum()
        try FileManager.default.removeItem(at: album)
        try await waitUntil { model.files.isEmpty }
        #expect(model.files.isEmpty)
        #expect(model.index == nil)
    }

    @Test("Moving to a neighbor right after the folder is gone doesn't step through every missing image")
    func folderRemovedDoesNotStepThroughMissingImages() async throws {
        let album = try openAlbum()
        // Record the shown image indexes (stepping through would add the missing images' indexes one after another)
        var shown: [Int] = []
        let subscription = model.$index.dropFirst().sink { if let index = $0 { shown.append(index) } }
        defer { subscription.cancel() }

        try FileManager.default.removeItem(at: album)
        model.previous()   // Move to the missing b.png before the folder watcher rereads
        try await waitUntil { model.files.isEmpty }

        #expect(model.files.isEmpty)
        #expect(shown.count <= 1)   // Only once, to the image moved to (b.png). No stepping beyond it
    }
}
