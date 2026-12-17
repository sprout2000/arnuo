import AppKit
import Combine
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// When the shown image's folder is renamed or moved
@MainActor
@Suite("Folder rename")
struct FolderRenameTests {
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }

    /// Waits until the folder watcher notices the change and rereads (up to 3 seconds)
    private func waitUntilFolder(is name: String) async throws {
        for _ in 0..<60 where model.currentURL?.deletingLastPathComponent().lastPathComponent != name {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("Renaming the folder keeps the list and the shown image")
    func keepsListAfterRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        try root.writeImage("album/c.png")
        model.open(url: root.file("album/b.png"))
        #expect(model.files.count == 3)

        try FileManager.default.moveItem(at: album, to: root.file("renamed"))
        try await waitUntilFolder(is: "renamed")

        #expect(model.files.count == 3)
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == "renamed")
        // Writing allSatisfy directly in #expect fails in the macro expansion, so compute the result first
        let allExist = model.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        #expect(allExist)
    }

    @Test("Moving the folder elsewhere keeps the list and the shown image")
    func keepsListAfterMove() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.makeFolder("other")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        model.open(url: root.file("album/a.png"))

        try FileManager.default.moveItem(at: album, to: root.file("other/moved"))
        try await waitUntilFolder(is: "moved")

        #expect(model.files.count == 2)
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == "moved")
    }

    @Test("Renaming the folder keeps the rotation")
    func keepsRotationAfterRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        model.open(url: root.file("album/a.png"))
        model.rotateRight()
        model.next()          // Rotate b.png twice
        model.rotateRight()
        model.rotateRight()

        try FileManager.default.moveItem(at: album, to: root.file("renamed"))
        try await waitUntilFolder(is: "renamed")

        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentRotation == 2)
        model.previous()      // Back to a.png
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.currentRotation == 1)
    }

    // MARK: - Renaming files

    /// Waits until the folder watcher notices the change and rereads (up to 3 seconds)
    private func waitUntilFile(named name: String) async throws {
        for _ in 0..<60 where !model.files.contains(where: { $0.lastPathComponent == name }) {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("Renaming the folder doesn't give its images the rotation of same-named images in a folder opened before")
    func renamingFolderIgnoresOtherFoldersRotations() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.makeFolder("first")
        let album = try root.makeFolder("album")
        try root.writeImage("first/x.png")
        try root.writeImage("album/x.png")
        try root.writeImage("album/y.png")
        model.open(url: root.file("first/x.png"))
        model.rotateRight()
        model.open(url: root.file("album/y.png"))

        try FileManager.default.moveItem(at: album, to: root.file("renamed"))
        try await waitUntilFolder(is: "renamed")
        model.previous()

        #expect(model.currentURL?.lastPathComponent == "x.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == "renamed")
        #expect(model.currentRotation == 0)
    }

    @Test("Renaming the shown image keeps showing the same image, with its rotation")
    func keepsCurrentImageAfterFileRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("b.png"))
        model.rotateRight()

        try FileManager.default.moveItem(at: root.file("b.png"), to: root.file("z.png"))
        try await waitUntilFile(named: "z.png")

        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png", "z.png"])
        #expect(model.currentURL?.lastPathComponent == "z.png")
        #expect(model.currentRotation == 1)
    }

    @Test("A renamed image is found again by its file identifier (e.g. to move it to the Trash after confirming)")
    func findsRenamedImageByIdentifier() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("b.png"))
        let url = try #require(model.currentURL)
        let identifier = model.fileIdentifiers[url]
        let listed = model.listedFiles
        #expect(identifier != nil)
        #expect(model.listedURL(of: url, listedThen: listed) == url)

        try FileManager.default.moveItem(at: root.file("b.png"), to: root.file("z.png"))
        try await waitUntilFile(named: "z.png")
        #expect(model.listedURL(of: url, listedThen: listed)?.lastPathComponent == "z.png")
        // Not found once it's no longer listed
        #expect(model.listedURL(of: url, listedThen: ListedFiles(files: listed.files, identifiers: [:])) == nil)
    }

    @Test("Renaming a compared image keeps it in the comparison")
    func keepsComparedImageAfterFileRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("b.png"))
        let c = try #require(model.files.first { $0.lastPathComponent == "c.png" })
        model.toggleCompare(c)   // b.png and c.png
        #expect(model.isComparing)
        let ids = Set(model.compareIDs.values)

        try FileManager.default.moveItem(at: root.file("c.png"), to: root.file("0.png"))
        try await waitUntilFile(named: "0.png")

        #expect(model.isComparing)
        #expect(model.compareURLs.map(\.lastPathComponent) == ["0.png", "b.png"])   // In thumbnail order
        // The renamed image keeps its ID (so the compare view keeps its view, zoom and position, even though the order changed)
        #expect(Set(model.compareIDs.values) == ids)
        // (compare by name: the model's URL can differ in form from the test's, e.g. /private/var and /var)
        let renamedHasID = model.compareIDs.keys.contains { $0.lastPathComponent == "0.png" }
        #expect(renamedHasID)
    }

    @Test("Each compared image has an ID by URL; unchecking one drops its ID and the others keep theirs")
    func compareIDsFollowSelection() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("a.png"))
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        let c = try #require(model.files.first { $0.lastPathComponent == "c.png" })
        model.toggleCompare(b)   // a.png and b.png
        model.toggleCompare(c)
        let idOfB = model.compareIDs[b]
        #expect(idOfB != nil)
        #expect(model.compareIDs.count == 3)

        model.toggleCompare(c)   // Uncheck c.png
        #expect(model.compareIDs[c] == nil)
        #expect(model.compareIDs[b] == idOfB)
    }

    @Test("Trash folders are recognized, both the home folder's and an external disk's", arguments: [
        ("/Users/me/.Trash/photos", true),
        ("/Volumes/Disk/.Trashes/501/photos", true),
        ("/Volumes/Disk/.Trashes/501/photos/a.png", true),
        ("/Users/me/Pictures/photos", false),
        ("/Users/me/Pictures/.Trash photos", false),
        ("/Volumes/Disk/Trashes/photos", false),
    ])
    func recognizesTrash(path: String, inTrash: Bool) {
        #expect(ViewerModel.isInTrash(URL(fileURLWithPath: path)) == inTrash)
    }

    @Test("Renamed files are matched by file identifier (files only added or removed aren't matched)")
    func renamedFilesMatchByIdentifier() {
        let folder = URL(fileURLWithPath: "/tmp/album", isDirectory: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        let renamed = ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png"), file("c.png")],
            identifiers: [file("a.png"): 1, file("b.png"): 2, file("c.png"): 3],
            to: [file("a.png"), file("c.png"), file("d.png"), file("z.png")],
            identifiers: [file("a.png"): 1, file("c.png"): 3, file("d.png"): 4, file("z.png"): 2])
        #expect(renamed == [file("b.png"): file("z.png")])
    }

    @Test("A file renamed over another, and two files whose names were swapped, are matched too")
    func renamedFilesMatchOverwritesAndSwaps() {
        let folder = URL(fileURLWithPath: "/tmp/album", isDirectory: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        // a.png renamed over b.png
        #expect(ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 1, file("b.png"): 2],
            to: [file("b.png")], identifiers: [file("b.png"): 1]) == [file("a.png"): file("b.png")])
        // a.png and b.png swapped
        #expect(ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 1, file("b.png"): 2],
            to: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 2, file("b.png"): 1])
            == [file("a.png"): file("b.png"), file("b.png"): file("a.png")])
        // a.png kept as a backup (a~.png) and saved anew: a.png stays the shown name, the backup is a new file
        #expect(ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 1, file("b.png"): 2],
            to: [file("a.png"), file("a~.png"), file("b.png")],
            identifiers: [file("a.png"): 3, file("a~.png"): 1, file("b.png"): 2]).isEmpty)
        // Saved again the same way, replacing the earlier backup: a.png still stays the shown name
        #expect(ViewerModel.renamedFiles(
            from: [file("a.png"), file("a~.png")], identifiers: [file("a.png"): 3, file("a~.png"): 1],
            to: [file("a.png"), file("a~.png")], identifiers: [file("a.png"): 4, file("a~.png"): 3]).isEmpty)
        // b.png replaced by a new file (saved over it): not a rename
        #expect(ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 1, file("b.png"): 2],
            to: [file("a.png"), file("b.png")], identifiers: [file("a.png"): 1, file("b.png"): 3]).isEmpty)
    }

    /// Renames with rename(2), which replaces a file already at the destination (FileManager's move refuses to)
    private func rename(_ from: URL, to: URL) throws {
        guard Darwin.rename(from.path, to.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    @Test("Renaming the shown image over another keeps showing it, with its rotation; the replaced file's rotation is dropped")
    func keepsCurrentImageAfterRenameOverAnother() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("a.png"))
        model.rotateRight()
        model.next()   // Rotate b.png twice
        model.rotateRight()
        model.rotateRight()
        model.previous()

        try rename(root.file("a.png"), to: root.file("b.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(model.files.map(\.lastPathComponent) == ["b.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentRotation == 1)
    }

    @Test("Swapping the names of two images keeps showing the same image, and each keeps its rotation")
    func keepsImagesAfterSwappingNames() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        model.rotateRight()
        model.next()   // Rotate b.png twice
        model.rotateRight()
        model.rotateRight()
        model.previous()

        try rename(root.file("a.png"), to: root.file("swap"))
        try rename(root.file("b.png"), to: root.file("a.png"))
        try rename(root.file("swap"), to: root.file("b.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentRotation == 1)
        model.previous()
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.currentRotation == 2)
    }

    @Test("When another image is renamed over one of two compared images, the comparison ends and shows the other")
    func renameOverComparedImageEndsComparison() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("b.png"))
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)
        #expect(model.isComparing)

        try rename(root.file("c.png"), to: root.file("a.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(!model.isComparing)
        #expect(model.compareSelection.isEmpty)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("After two names are swapped, an image is found by its file identifier, not by its old name")
    func listedURLFollowsSwappedFile() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        #expect(model.fileIdentifiers[a] != nil)
        let listed = model.listedFiles

        try rename(root.file("a.png"), to: root.file("swap"))
        try rename(root.file("b.png"), to: root.file("a.png"))
        try rename(root.file("swap"), to: root.file("b.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(model.listedURL(of: a, listedThen: listed)?.lastPathComponent == "b.png")
    }

    @Test("A new file under the same name (e.g. saved over by another app) isn't taken for the image (Move to Trash asks again)")
    func listedURLDoesNotTakeFileSavedOver() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let identifier = try #require(model.fileIdentifiers[a])
        let listed = model.listedFiles

        // Saved the usual way: written to a new file, then renamed over the old one
        try root.writeImage("new.tmp")
        try rename(root.file("new.tmp"), to: root.file("a.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(model.fileIdentifiers[a] != identifier)
        #expect(model.listedURL(of: a, listedThen: listed) == nil)
    }

    @Test("When another app keeps the old file as a backup and saves anew, the backup isn't taken for the image")
    func listedURLDoesNotFollowBackup() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        #expect(model.fileIdentifiers[a] != nil)
        let listed = model.listedFiles

        // a.png is kept as a~.png, and a new a.png is written
        try rename(root.file("a.png"), to: root.file("a~.png"))
        try root.writeImage("a.png")
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        // The folder reread keeps showing a.png, and Move to Trash and Resize Image don't act on the backup
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.listedURL(of: a, listedThen: listed) == nil)
    }

    @Test("Resize Image resizes the image the panel was opened for: under its name, or its new name after a rename")
    func resizeTargetFollowsImage() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let listed = model.listedFiles
        #expect(model.resizeTarget(of: a, listedThen: listed) == a)

        try rename(root.file("a.png"), to: root.file("z.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(model.resizeTarget(of: a, listedThen: listed)?.lastPathComponent == "z.png")
    }

    @Test("A save panel opened just after the image was saved over, before the folder is reread, saves that file")
    func savePanelTakesFileSavedOverBeforeItOpened() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)

        // Saved over (e.g. by Save As under the same name) just before the panel opens; the folder hasn't been reread
        try root.writeImage("new.tmp", width: 80, height: 80)
        try rename(root.file("new.tmp"), to: root.file("a.png"))
        #expect(model.resizeTarget(of: a, listedThen: model.listedFiles) == nil)
        let listed = model.listingAsOpened(a)
        #expect(model.resizeTarget(of: a, listedThen: listed) == a)

        // Also once the folder is reread while the panel is open
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(model.resizeTarget(of: a, listedThen: listed) == a)

        // A rename while the panel is open is still followed
        try rename(root.file("a.png"), to: root.file("z.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(model.resizeTarget(of: a, listedThen: listed)?.lastPathComponent == "z.png")
    }

    @Test("Resize Image doesn't resize another file saved under the image's name, also before the folder is reread")
    func resizeTargetRejectsFileSavedOver() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let listed = model.listedFiles

        // Saved the usual way (a new file renamed over the old one); the folder hasn't been reread yet
        try root.writeImage("new.tmp", width: 80, height: 80)
        try rename(root.file("new.tmp"), to: root.file("a.png"))
        #expect(model.resizeTarget(of: a, listedThen: listed) == nil)

        // Nor once it has been reread
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(model.resizeTarget(of: a, listedThen: listed) == nil)
    }

    @Test("Resize Image doesn't resize the backup or the new file when another app keeps a backup and saves anew")
    func resizeTargetRejectsBackupAndNewFile() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let listed = model.listedFiles

        try rename(root.file("a.png"), to: root.file("a~.png"))
        try root.writeImage("a.png", width: 80, height: 80)
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(model.resizeTarget(of: a, listedThen: listed) == nil)
    }

    @Test("Resize Image finds nothing when the image was deleted")
    func resizeTargetIsNilWhenDeleted() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let listed = model.listedFiles

        try FileManager.default.removeItem(at: root.file("a.png"))
        #expect(model.resizeTarget(of: a, listedThen: listed) == nil)
    }

    @Test("A file that replaces an image under the same name and date updates the views (they show images by file identifier)")
    func replacementWithSameDateUpdatesViews() throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try root.writeImage("a.png")
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.file("a.png").path)
        model.open(url: root.file("a.png"))
        let a = try #require(model.currentURL)
        let identifier = try #require(model.fileIdentifiers[a])
        var changes = 0
        let observer = model.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }

        // Rereading an unchanged folder doesn't redraw
        model.applyFolderListing(ViewerModel.listFolder(root.url))
        #expect(changes == 0)

        // A copy that kept its date replaces it: only the file identifier changes
        try root.writeImage("new.tmp", width: 80, height: 80)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: root.file("new.tmp").path)
        try rename(root.file("new.tmp"), to: root.file("a.png"))
        model.applyFolderListing(ViewerModel.listFolder(root.url))

        #expect(model.modificationDates[a] == date)
        #expect(model.fileIdentifiers[a] != identifier)
        #expect(changes > 0)
        #expect(model.currentURL == a)
    }

    @Test("Thumbnails are cached by file identifier too, so a file that replaced another with the same date gets its own")
    func thumbnailKeyIncludesIdentity() {
        let url = URL(fileURLWithPath: "/tmp/a.png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = ThumbnailKey(url: url, modified: date, identity: 1)
        let second = ThumbnailKey(url: url, modified: date, identity: 2)
        #expect(first != second)
        #expect(first.cacheKey != second.cacheKey)
        #expect(first.cacheKey == ThumbnailKey(url: url, modified: date, identity: 1).cacheKey)
    }
}
