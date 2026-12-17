import Foundation
import Testing
@testable import Arnuo

/// Opening an image in a folder that's listed in the background (folders on network volumes)
@MainActor
@Suite("Background listing")
struct BackgroundListingTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with three images, a.png to c.png, treated as a network folder
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false
        model.listsFolderInBackground = { _ in true }
        folder.closesBeforeRemoval(model)
    }

    /// Waits until the folder has been listed (up to 3 seconds)
    private func waitUntilListed() async throws {
        for _ in 0..<60 where model.files.count < 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("Folders on this Mac are listed right away")
    func localFolderIsListedRightAway() {
        #expect(ViewerModel.isOnLocalVolume(folder.url))
        let local = ViewerModel()
        local.addsToRecentDocuments = false
        folder.closesBeforeRemoval(local)
        local.open(url: folder.file("b.png"))
        #expect(local.files.count == 3)
        local.close()
    }

    @Test("The opened image is shown alone first, then the other images are added, keeping it shown")
    func showsOpenedImageFirst() async throws {
        #expect(model.open(url: folder.file("b.png")))
        #expect(model.files.count == 1)
        #expect(model.currentURL?.lastPathComponent == "b.png")

        try await waitUntilListed()
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("A rotation set while the folder is being listed is kept")
    func keepsRotationWhileListing() async throws {
        model.open(url: folder.file("b.png"))
        model.rotateRight()
        try await waitUntilListed()
        #expect(model.files.count == 3)
        #expect(model.currentRotation == 1)
    }

    @Test("Moving to another image doesn't wait for the network volume: the file is looked up in the background, then checked")
    func currentFileIsLookedUpInBackground() async throws {
        model.open(url: folder.file("b.png"))
        try await waitUntilListed()
        final class Warnings { var count = 0 }
        let warnings = Warnings()
        model.notesWarning = { _ in warnings.count += 1 }
        // A file server slow to answer, which says c.png is no longer on the Mac
        model.looksUpCurrentFile = { lookup in
            Thread.sleep(forTimeInterval: 1)
            return ViewerModel.CurrentFileState(exists: true, isDownloaded: lookup.url.lastPathComponent != "c.png",
                                                folderExists: true)
        }
        model.next()
        #expect(model.currentURL?.lastPathComponent == "c.png")

        // The window keeps answering while the lookup waits
        let clock = ContinuousClock()
        let start = clock.now
        try await Task.sleep(for: .milliseconds(100))
        #expect(clock.now - start < .milliseconds(600))
        #expect(model.files.count == 3)

        // Once it answers, the image is checked as before: removed from the list with a warning
        for _ in 0..<60 where model.files.count == 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(warnings.count == 1)
    }

    /// Counts the lookups made off the main actor
    final class LookupCount: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        /// Counts one more lookup and returns how many there have been
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    @Test("A check asked for while the lookup is under way isn't dropped: the image is looked up again afterwards")
    func checkDuringLookupIsRunAgain() async throws {
        model.open(url: folder.file("b.png"))
        try await waitUntilListed()
        // Let the lookups of opening finish first: one still under way when the lookup is replaced would take the
        // check asked for below, and the slow lookup would then start after it (and rightly count as up to date)
        try await Task.sleep(for: .milliseconds(50))
        for _ in 0..<200 where model.isLookingUpCurrentFile {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!model.isLookingUpCurrentFile)
        final class Warnings { var count = 0 }
        let warnings = Warnings()
        model.notesWarning = { _ in warnings.count += 1 }
        // The first lookup (slow) still finds c.png; by the second one, it was returned to iCloud only
        let count = LookupCount()
        model.looksUpCurrentFile = { lookup in
            let n = count.next()
            if n == 1 { Thread.sleep(forTimeInterval: 0.5) }
            return ViewerModel.CurrentFileState(exists: true, isDownloaded: n == 1 || lookup.url.lastPathComponent != "c.png",
                                                folderExists: true)
        }
        model.next()
        #expect(model.currentURL?.lastPathComponent == "c.png")
        // A reread finds c.png changed while the first lookup waits
        try await Task.sleep(for: .milliseconds(100))
        model.checkCurrentFile()
        #expect(model.currentFileRecheckRequested)

        // Up to 10 seconds: the lookups run on the shared thread pool, which can be slow while other tests run
        for _ in 0..<200 where model.files.count == 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(warnings.count == 1)
    }

    @Test("A lookup made before the folder was watched anew isn't used for the folder watched now")
    func lookupForEarlierWatcherIsNotUsed() async throws {
        model.open(url: folder.file("b.png"))
        try await waitUntilListed()
        // The first lookup (slow) finds the folder gone; the folder then there is fine
        let count = LookupCount()
        model.looksUpCurrentFile = { _ in
            if count.next() == 1 {
                Thread.sleep(forTimeInterval: 0.5)
                return ViewerModel.CurrentFileState(exists: false, isDownloaded: true, folderExists: false)
            }
            return ViewerModel.CurrentFileState(exists: true, isDownloaded: true, folderExists: true)
        }
        model.next()
        // The folder is made again under the same path and watched anew while the lookup waits
        try await Task.sleep(for: .milliseconds(100))
        model.watchFolder(folder.url)

        try await Task.sleep(for: .milliseconds(1000))
        #expect(model.files.count == 3)
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("For a missing file, the lookup also reads whether it was in the watched folder and where the folder went")
    func lookupReadsFolderForMissingFile() throws {
        let missing = folder.file("gone.png")
        let fd = Darwin.open(folder.url.path, O_EVTONLY)
        defer { Darwin.close(fd) }
        let state = ViewerModel.currentFileState(of: .init(url: missing, watchedFolder: folder.url, watchedFolderFD: fd))
        #expect(!state.exists)
        #expect(state.folderExists)
        #expect(state.isInWatchedFolder)
        #expect(state.movedFolder == nil)

        // After the folder is renamed, the descriptor tells where it went
        let renamed = folder.url.deletingLastPathComponent()
            .appendingPathComponent(folder.url.lastPathComponent + "-renamed", isDirectory: true)
        try FileManager.default.moveItem(at: folder.url, to: renamed)
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        let moved = ViewerModel.currentFileState(of: .init(url: missing, watchedFolder: folder.url, watchedFolderFD: fd))
        #expect(!moved.folderExists)
        #expect(moved.movedFolder?.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)
    }

    @Test("If another image is opened meanwhile, the earlier listing isn't used")
    func laterOpenWins() async throws {
        let other = try TemporaryFolder()
        try other.writeImage("x.png")
        other.closesBeforeRemoval(model)
        model.open(url: folder.file("b.png"))
        model.listsFolderInBackground = { _ in false }
        model.open(url: other.file("x.png"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.files.map(\.lastPathComponent) == ["x.png"])
        #expect(model.currentURL?.lastPathComponent == "x.png")
    }

    @Test("The opened image's file identifier is known right away, before the folder is listed")
    func openedImageIdentifierIsKnownRightAway() throws {
        model.open(url: folder.file("b.png"))
        let b = try #require(model.currentURL)
        #expect(model.files.count == 1)
        #expect(model.fileIdentifiers[b] == ViewerModel.fileIdentifier(of: b))
        #expect(model.fileIdentifiers[b] != nil)
    }

    @Test("If the opened image is renamed while the folder is listed, it's shown under its new name with its rotation")
    func renamedWhileListingKeepsImage() async throws {
        model.open(url: folder.file("b.png"))
        model.rotateRight()
        // Renamed before the listing starts (it runs once this test yields)
        try FileManager.default.moveItem(at: folder.file("b.png"), to: folder.file("z.png"))

        try await waitUntilListed()
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png", "z.png"])
        #expect(model.currentURL?.lastPathComponent == "z.png")
        #expect(model.currentRotation == 1)
        #expect(!model.rotations.keys.contains { $0.lastPathComponent == "b.png" })
        // It stays there (not taken for a missing image)
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.currentURL?.lastPathComponent == "z.png")
    }

    /// Waits until the list holds that many images (up to 3 seconds)
    private func waitUntil(count: Int) async throws {
        for _ in 0..<60 where model.files.count != count {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("If moving the opened image to the Trash fails while the folder is listed, the other images are shown")
    func failedTrashWhileListingShowsOthers() async throws {
        model.open(url: folder.file("b.png"))
        #expect(model.files.count == 1)
        // Move to Trash fails (e.g. a network volume without a Trash): the image is rejected and leaves the list
        model.reject(try #require(model.currentURL))
        #expect(model.files.isEmpty)

        try await waitUntil(count: 2)
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "c.png")   // The image after it

        // It stays out when the folder is reread (the file is still there)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png"])
    }

    @Test("If the opened image is moved to the Trash while the folder is listed, the image after it is shown")
    func trashWhileListingShowsNext() async throws {
        model.open(url: folder.file("b.png"))
        // As Move to Trash does (without filling the real Trash): the file goes, leaves the list, and the folder is reread
        let b = try #require(model.currentURL)
        try FileManager.default.removeItem(at: b)
        model.removeFromList(b)
        model.discardPendingReread()

        try await waitUntil(count: 2)
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "c.png")
        // The reread after the listing keeps it
        try await Task.sleep(for: .milliseconds(600))
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("If the last image was opened and removed while the folder is listed, the image before it is shown")
    func removedLastWhileListingShowsPrevious() async throws {
        model.open(url: folder.file("c.png"))
        model.reject(try #require(model.currentURL))
        try await waitUntil(count: 2)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("A closed window isn't filled by a listing that finishes afterward")
    func closeDiscardsListing() async throws {
        model.open(url: folder.file("b.png"))
        model.close()
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.files.isEmpty)
    }
}
