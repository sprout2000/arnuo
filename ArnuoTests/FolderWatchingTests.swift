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

    @Test("When the folder is deleted and made again, a reread (e.g. on coming back to Arnuo) watches the new folder")
    func rereadWatchesRecreatedFolder() async throws {
        model.open(url: folder.file("a.png"))

        // Delete the folder and make it again at the same place (like ejecting a card and inserting it again)
        try FileManager.default.removeItem(at: folder.url)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeImage("a.png")
        try folder.writeImage("b.png")
        #expect(!model.isWatchingFolder(folder.url))

        model.refreshFolder()   // What Arnuo does when it becomes the active app
        try await waitUntil { model.isWatchingFolder(folder.url) }
        #expect(model.isWatchingFolder(folder.url))
        try await waitUntil { names == ["a.png", "b.png"] }
        // Later changes in the new folder are noticed without another reread
        try folder.writeImage("c.png")
        try await waitUntil { names.count == 3 }
        #expect(names == ["a.png", "b.png", "c.png"])
    }

    @Test("A folder deleted and made again a second time is watched again by a reread too")
    func rereadWatchesFolderRecreatedTwice() async throws {
        model.open(url: folder.file("a.png"))
        for round in 1...2 {
            // Delete the folder and make it again at the same place (like ejecting a card and inserting it again)
            try FileManager.default.removeItem(at: folder.url)
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
            try folder.writeImage("a.png")
            #expect(!model.isWatchingFolder(folder.url))

            model.refreshFolder()   // What Arnuo does when it becomes the active app
            try await waitUntil { model.isWatchingFolder(folder.url) && names == ["a.png"] }
            #expect(model.isWatchingFolder(folder.url), "round \(round)")
            // Let the reread that follows starting the watcher run, as it would before the next eject
            try await waitUntil { !model.rereadFollowsRewatch }
            try await Task.sleep(for: .milliseconds(100))
        }
        // Changes in the folder made the second time are noticed without another reread
        try folder.writeImage("b.png")
        try await waitUntil { names.count == 2 }
        #expect(names == ["a.png", "b.png"])
    }

    @Test("A folder found again is watched again even if the reread after starting its watcher couldn't list it")
    func rewatchesAfterFailedFollowUpReread() async throws {
        model.open(url: folder.file("a.png"))
        let failing = Flag()
        model.listsFolderForReread = { url, links in
            failing.isSet ? nil : ViewerModel.listFolder(url, includingLinks: links)
        }
        // The folder is lost and found: a reread starts watching it again
        try FileManager.default.removeItem(at: folder.url)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeImage("a.png")
        model.refreshFolder()
        try await waitUntil { model.rereadFollowsRewatch }
        // The reread that follows can't list it (e.g. the card was taken out again meanwhile)
        failing.set(true)
        try await waitUntil { !model.rereadFollowsRewatch }
        try await Task.sleep(for: .milliseconds(200))
        failing.set(false)

        // The folder is lost and found again: the next reread watches it again
        try FileManager.default.removeItem(at: folder.url)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try folder.writeImage("a.png")
        #expect(!model.isWatchingFolder(folder.url))
        model.refreshFolder()
        try await waitUntil { model.isWatchingFolder(folder.url) }
        #expect(model.isWatchingFolder(folder.url))
    }

    @Test("A folder renamed while a reread lists it is followed, rather than losing its watcher and emptying the list")
    func renameDuringRereadIsFollowed() async throws {
        let root = try TemporaryFolder()
        let photos = root.file("photos"), moved = root.file("moved")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.png", "b.png", "c.png"] {
            try FileManager.default.copyItem(at: folder.file(name), to: photos.appendingPathComponent(name))
        }
        root.closesBeforeRemoval(model)
        model.open(url: photos.appendingPathComponent("b.png"))
        var emptied = false
        let observer = model.$files.sink { if $0.isEmpty { emptied = true } }
        defer { observer.cancel() }
        // The folder is renamed right after the reread listed it
        let first = FirstCall()
        model.listsFolderForReread = { url, links in
            let listing = ViewerModel.listFolder(url, includingLinks: links)
            if first.take() { try? FileManager.default.moveItem(at: photos, to: moved) }
            return listing
        }
        model.refreshFolder()

        try await waitUntil { model.currentURL?.path.contains("/moved/") == true }
        #expect(model.currentURL?.path.contains("/moved/") == true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!emptied)
        #expect(names == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
    }

    @Test("A reread that finds the watcher stopped starts it again and rereads once more, and no more than that")
    func stoppedWatcherIsStartedAgainOnce() async throws {
        model.open(url: folder.file("a.png"))
        let counter = Counter()
        model.listsFolderForReread = { url, links in
            counter.add()
            return ViewerModel.listFolder(url, includingLinks: links)
        }
        // The watcher stopped, and its descriptor is unknown: every reread finds it doesn't watch the folder
        model.folderWatcher?.cancel()
        model.watchedFolderFD = nil
        model.refreshFolder()
        // The reread, and one more after the watcher was started again (waited for, as the main actor may be busy
        // with other tests); then none after that, well past the 0.3 seconds a reread waits
        try await waitUntil { counter.value >= 2 }
        #expect(counter.value == 2)
        try await Task.sleep(for: .milliseconds(1000))
        #expect(counter.value == 2)
        #expect(model.isWatchingFolder(folder.url))
    }

    @Test("On a network folder, a reread finds where a moved folder went in the background and follows it")
    func networkRereadFollowsMovedFolder() async throws {
        let root = try TemporaryFolder()
        let photos = root.file("photos"), moved = root.file("moved")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.png", "b.png", "c.png"] {
            try FileManager.default.copyItem(at: folder.file(name), to: photos.appendingPathComponent(name))
        }
        root.closesBeforeRemoval(model)
        model.listsFolderInBackground = { _ in true }
        model.open(url: photos.appendingPathComponent("b.png"))
        try await waitUntil { names.count == 3 }

        try FileManager.default.moveItem(at: photos, to: moved)
        model.refreshFolder()
        // Not looked up on the main actor: the list still has the old location right after the call
        #expect(model.currentURL?.path.contains("/photos/") == true)
        try await waitUntil { model.currentURL?.path.contains("/moved/") == true }
        #expect(model.currentURL?.path.contains("/moved/") == true)
        #expect(names == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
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
        try appendInPlace(url, Data([0]))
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

    @Test("Changes to a folder opened while an earlier folder's move was being followed aren't lost")
    func rereadsFolderOpenedWhileFollowingMove() async throws {
        let other = try TemporaryFolder()
        try other.writeImage("x.png")
        model.open(url: folder.file("a.png"))
        // The watched folder moved: its new location is being listed. Meanwhile an image in another folder is opened
        model.relocateFolder(to: folder.url)
        model.open(url: other.file("x.png"))
        other.closesBeforeRemoval(model)
        // Stop the watcher, so only the reread after the move can notice the change below
        model.folderWatcher?.cancel()
        model.watchedFolderFD = nil

        try other.writeImage("y.png")
        model.refreshFolder()   // Skipped while the move is followed
        try await waitUntil { names.contains("y.png") }
        #expect(names == ["x.png", "y.png"])
        #expect(currentName == "x.png")
    }

    @Test("An image moved to the Trash doesn't come back from a reread that listed the folder before")
    func trashedImageDoesNotComeBack() async throws {
        model.open(url: folder.file("a.png"))
        // The listed URL (the folder's path is listed with /private/var for /var)
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        // A reread already under way, which listed the folder while b.png was there
        let earlier = ViewerModel.listFolder(folder.url)
        let first = FirstCall()
        model.listsFolderForReread = { url, links in
            if first.take() {
                Thread.sleep(forTimeInterval: 0.1)
                return earlier
            }
            return ViewerModel.listFolder(url, includingLinks: links)
        }
        model.refreshFolder()

        // b.png is moved to the Trash (as Move to Trash does, without filling the real Trash)
        try FileManager.default.removeItem(at: b)
        model.removeFromList(b)
        model.discardPendingReread()
        var cameBack = false
        let observer = model.$files.sink { files in
            if files.contains(where: { $0.lastPathComponent == "b.png" }) { cameBack = true }
        }
        defer { observer.cancel() }

        try await Task.sleep(for: .milliseconds(800))
        #expect(!cameBack)
        #expect(names == ["a.png", "c.png"])
    }

    @Test("Move to Trash right after the folder was moved, before Arnuo follows it, moves the image at its new location")
    func trashRightAfterFolderMove() async throws {
        let root = try TemporaryFolder()
        let photos = root.file("photos"), moved = root.file("moved")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.png", "b.png", "c.png"] {
            try FileManager.default.copyItem(at: folder.file(name), to: photos.appendingPathComponent(name))
        }
        root.closesBeforeRemoval(model)
        model.open(url: photos.appendingPathComponent("b.png"))
        let b = try #require(model.currentURL)
        var trashed: [URL] = []
        model.movesItemToTrash = { url in
            try FileManager.default.removeItem(at: url)   // Without filling the real Trash
            trashed.append(url)
            return nil
        }

        // The folder is renamed in the Finder, and the image moved to the Trash before the reread notices
        try FileManager.default.moveItem(at: photos, to: moved)
        model.trash(b)

        // The image in the folder's new location (compared as files: /var is listed as /private/var)
        #expect(trashed.count == 1)
        #expect(trashed.first.map { $0.deletingLastPathComponent().lastPathComponent } == "moved")
        #expect(trashed.first?.lastPathComponent == "b.png")
        #expect(!names.contains("b.png"))
        #expect(model.rejectedFiles.isEmpty)   // Not treated as an image that couldn't be moved
        try await waitUntil { model.currentURL?.path.contains("/moved/") == true }
        #expect(names == ["a.png", "c.png"])
        #expect(currentName == "c.png")
    }

    @Test("A reread that can't list the folder because it was just moved follows it, rather than emptying the list")
    func rereadFailingAfterFolderMoveFollowsIt() async throws {
        let root = try TemporaryFolder()
        let photos = root.file("photos"), moved = root.file("moved")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.png", "b.png", "c.png"] {
            try FileManager.default.copyItem(at: folder.file(name), to: photos.appendingPathComponent(name))
        }
        root.closesBeforeRemoval(model)
        model.open(url: photos.appendingPathComponent("b.png"))
        var emptied = false
        let observer = model.$files.sink { if $0.isEmpty { emptied = true } }
        defer { observer.cancel() }

        // The folder is renamed after a reread checked it hadn't moved, and before it listed it: the listing fails
        try FileManager.default.moveItem(at: photos, to: moved)
        model.applyFolderListing(nil)

        try await waitUntil { model.currentURL?.path.contains("/moved/") == true }
        #expect(!emptied)
        #expect(names == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
    }
}

/// A flag set and read from any thread
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
    var isSet: Bool { lock.withLock { value } }
}

/// Counts calls (from any thread)
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// True only the first time it's asked (from any thread)
private final class FirstCall: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false

    func take() -> Bool {
        lock.withLock {
            defer { called = true }
            return !called
        }
    }
}
