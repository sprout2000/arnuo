import AppKit
import Foundation
import Testing
@testable import Arnuo

/// Undo of Move to Trash: putting the image back where it was, and Redo moving it to the Trash again
@MainActor
@Suite("Put back from the Trash")
struct PutBackTests {
    let folder: TemporaryFolder
    /// Stands in for the Trash, so the real one isn't filled
    let trash: TemporaryFolder
    let model: ViewerModel
    let undoManager = UndoManager()
    /// The warnings shown, in place of alerts
    let warnings = WarningLog()

    final class WarningLog { var messages: [String] = [] }

    /// Prepares a folder with a.png, b.png and c.png and opens b.png
    init() throws {
        folder = try TemporaryFolder()
        trash = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        // Undo groups are opened by hand: without a running event loop none would be opened for each action
        undoManager.groupsByEvent = false
        model.testUndoManager = undoManager
        let trashFolder = trash.url
        model.movesItemToTrash = { url in
            // Each item gets a folder of its own, as names can repeat in the Trash
            let place = trashFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let destination = place.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let log = warnings
        model.notesWarning = { log.messages.append($0) }
        model.open(url: folder.file("b.png"))
    }

    private var names: [String] { model.files.map(\.lastPathComponent) }
    private var currentName: String? { model.currentURL?.lastPathComponent }

    /// Waits until the condition holds (up to 3 seconds)
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The warning's message, as the app words it in the current language
    private func putBackFailed(_ name: String) -> String {
        String(localized: "“\(name)” couldn’t be put back.")
    }

    /// Moves the shown image to the Trash as one undoable action
    private func trashShownImage() throws {
        let url = try #require(model.currentURL)
        undoManager.beginUndoGrouping()
        model.trash(url)
        undoManager.endUndoGrouping()
    }

    @Test("Undo puts the image back where it was, as the same file, and shows it")
    func undoPutsBack() async throws {
        let identifier = ViewerModel.fileIdentifier(of: folder.file("b.png"))
        try trashShownImage()
        #expect(names == ["a.png", "c.png"])
        #expect(currentName == "c.png")
        #expect(undoManager.canUndo)
        #expect(undoManager.undoActionName == String(localized: "Move to Trash"))

        undoManager.undo()
        #expect(ViewerModel.fileIdentifier(of: folder.file("b.png")) == identifier)
        try await waitUntil { currentName == "b.png" }
        #expect(names == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
        #expect(warnings.messages.isEmpty)
    }

    @Test("Redo moves the put-back image to the Trash again, and Undo puts it back once more")
    func redoTrashesAgain() async throws {
        try trashShownImage()
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        #expect(undoManager.canRedo)

        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: folder.file("b.png").path))
        #expect(names == ["a.png", "c.png"])

        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        #expect(FileManager.default.fileExists(atPath: folder.file("b.png").path))
    }

    @Test("Several images come back in the reverse order they were moved")
    func undoInReverseOrder() async throws {
        try trashShownImage()   // b.png
        try trashShownImage()   // c.png
        #expect(names == ["a.png"])

        undoManager.undo()
        try await waitUntil { currentName == "c.png" }
        #expect(names == ["a.png", "c.png"])
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        #expect(names == ["a.png", "b.png", "c.png"])
    }

    @Test("If another file has taken the name, the image stays in the Trash and a warning is shown")
    func nameTakenIsNotReplaced() async throws {
        try trashShownImage()
        try folder.writeImage("b.png", width: 10, height: 10)   // Another file with the same name
        let other = ViewerModel.fileIdentifier(of: folder.file("b.png"))

        undoManager.undo()
        #expect(ViewerModel.fileIdentifier(of: folder.file("b.png")) == other)
        #expect(warnings.messages == [putBackFailed("b.png")])
        // The file is still in the Trash
        let inTrash = try FileManager.default.subpathsOfDirectory(atPath: trash.url.path)
        #expect(inTrash.contains { $0.hasSuffix("/b.png") })
    }

    @Test("An image put back is shown also if its folder is renamed before the folder is reread")
    func putBackFollowsFolderMove() async throws {
        try trashShownImage()
        let renamed = folder.url.deletingLastPathComponent()
            .appendingPathComponent(folder.url.lastPathComponent + "-renamed", isDirectory: true)
        undoManager.undo()
        try FileManager.default.moveItem(at: folder.url, to: renamed)
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        model.relocateFolder(to: renamed)

        try await waitUntil { model.currentURL?.deletingLastPathComponent().lastPathComponent == renamed.lastPathComponent
            && currentName == "b.png" }
        #expect(currentName == "b.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == renamed.lastPathComponent)
        #expect(model.restoredImage == nil)
    }

    /// Renames the folder to "<name>-renamed", and moves it back when the test ends
    private func renameFolder() throws -> URL {
        let renamed = folder.url.deletingLastPathComponent()
            .appendingPathComponent(folder.url.lastPathComponent + "-renamed", isDirectory: true)
        try FileManager.default.moveItem(at: folder.url, to: renamed)
        return renamed
    }

    private func folderName() -> String? { model.currentURL?.deletingLastPathComponent().lastPathComponent }

    @Test("An image moved to the Trash before its folder was renamed goes back into the folder where it is now")
    func putBackAfterFolderRenamed() async throws {
        try trashShownImage()
        let renamed = try renameFolder()
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        model.relocateFolder(to: renamed)
        try await waitUntil { folderName() == renamed.lastPathComponent }

        undoManager.undo()
        #expect(warnings.messages.isEmpty)
        #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        try await waitUntil { currentName == "b.png" }
        #expect(currentName == "b.png")
        #expect(folderName() == renamed.lastPathComponent)

        // Redo moves it to the Trash again from there
        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        #expect(names == ["a.png", "c.png"])
    }

    @Test("An image moved to the Trash just after its folder was renamed (before Arnuo followed) is put back in the same folder")
    func putBackAfterTrashFromRenamedFolder() async throws {
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.rotations[a] = 1   // A record that opening the folder anew would drop
        let renamed = try renameFolder()
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        try trashShownImage()   // Moved from the renamed folder
        #expect(!FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))

        undoManager.undo()
        #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        try await waitUntil { currentName == "b.png" && folderName() == renamed.lastPathComponent }
        #expect(currentName == "b.png")
        #expect(folderName() == renamed.lastPathComponent)
        // Followed as the same folder, not opened anew
        #expect(model.rotations.contains { $0.key.lastPathComponent == "a.png" && $0.value == 1 })
    }

    @Test("Undo right after the folder was renamed, before Arnuo followed it, puts the image back into the folder's new location")
    func putBackBeforeFollowingRename() async throws {
        let watched = try #require(model.watchedFolder)
        let b = folder.file("b.png")
        let identifier = ViewerModel.itemIdentifier(of: b)
        let folderIdentity = ViewerModel.folderIdentity(of: folder.url)
        try trashShownImage()
        let inTrash = try #require(FileManager.default.subpathsOfDirectory(atPath: trash.url.path)
            .first { $0.hasSuffix("b.png") }.map { trash.url.appendingPathComponent($0) })
        let renamed = try renameFolder()
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        // Its old path spelled as the watched folder's, as in a folder outside /var (here the images are listed
        // as /private/var and the folder as /var, so they wouldn't be taken for each other)
        let item = ViewerModel.TrashedImage(original: watched.appendingPathComponent("b.png"), inTrash: inTrash,
                                            identifier: identifier, folder: folderIdentity)
        // Before any reread has followed the move (in an undo group, as the Redo it registers needs one here)
        undoManager.beginUndoGrouping()
        model.putBack(item)
        undoManager.endUndoGrouping()
        #expect(warnings.messages.isEmpty)
        #expect(FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        try await waitUntil { currentName == "b.png" && folderName() == renamed.lastPathComponent }
        #expect(currentName == "b.png")
        #expect(folderName() == renamed.lastPathComponent)
    }

    @Test("Redo after the folder was renamed (and followed) moves the put-back image to the Trash from where it is now")
    func redoAfterFolderRenamed() async throws {
        try trashShownImage()
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        let renamed = try renameFolder()
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        model.relocateFolder(to: renamed)
        try await waitUntil { folderName() == renamed.lastPathComponent }

        #expect(undoManager.canRedo)
        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        #expect(names == ["a.png", "c.png"])
    }

    @Test("Redo right after the folder was renamed, before Arnuo followed it, also takes the image off the list")
    func redoBeforeFollowingRename() async throws {
        try trashShownImage()
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        let renamed = try renameFolder()
        defer { try? FileManager.default.moveItem(at: renamed, to: folder.url) }
        undoManager.redo()   // Before any reread has followed the move
        #expect(!FileManager.default.fileExists(atPath: renamed.appendingPathComponent("b.png").path))
        #expect(names == ["a.png", "c.png"])
    }

    @Test("A folder on another volume with the same file number isn't taken for the image's folder")
    func folderOnOtherVolumeIsNotMatched() async throws {
        let other = try TemporaryFolder()
        let original = try other.writeImage("x.png")
        let identifier = ViewerModel.itemIdentifier(of: original)
        let place = trash.url.appendingPathComponent("x", isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let inTrash = place.appendingPathComponent("x.png")
        try FileManager.default.moveItem(at: original, to: inTrash)
        // The watched folder's file number, on another volume
        let watched = try #require(ViewerModel.folderIdentity(of: folder.url))
        let item = ViewerModel.TrashedImage(
            original: original, inTrash: inTrash, identifier: identifier,
            folder: ViewerModel.FolderIdentity(device: watched.device &+ 1, inode: watched.inode))
        undoManager.beginUndoGrouping()
        model.putBack(item)
        undoManager.endUndoGrouping()
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: folder.file("x.png").path))
        model.close()
    }

    @Test("An image swiped to after Undo and before the reread isn't replaced by the one put back")
    func swipedImageWinsOverPutBack() async throws {
        try trashShownImage()   // c.png is shown
        undoManager.undo()
        #expect(model.swipe(-1))   // To a.png
        try await waitUntil { names == ["a.png", "b.png", "c.png"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(currentName == "a.png")
        #expect(model.restoredImage == nil)
    }

    @Test("An image chosen after Undo and before the reread isn't replaced by the one put back")
    func chosenImageWinsOverPutBack() async throws {
        try trashShownImage()
        undoManager.undo()
        let a = try #require(model.files.firstIndex { $0.lastPathComponent == "a.png" })
        model.select(a)
        try await waitUntil { names == ["a.png", "b.png", "c.png"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(currentName == "a.png")
        #expect(model.restoredImage == nil)
    }

    final class Flag: @unchecked Sendable { var isSet = false }

    @Test("If the reread after Undo can't list the folder, the image is shown by a later reread that can")
    func putBackShownAfterFailedReread() async throws {
        try trashShownImage()
        let failing = Flag()
        failing.isSet = true
        model.listsFolderForReread = { url, links in
            failing.isSet ? nil : ViewerModel.listFolder(url, includingLinks: links)
        }
        undoManager.undo()
        try await Task.sleep(for: .milliseconds(600))   // The reread after Undo has run, and couldn't list it
        #expect(model.restoredImage != nil)

        failing.isSet = false
        model.refreshFolder()
        try await waitUntil { currentName == "b.png" }
        #expect(currentName == "b.png")
    }

    @Test("A refused Redo is put back at once, so an action registered right after it isn't undone in its place")
    func keptRedoDoesNotUndoLaterAction() async throws {
        try trashShownImage()
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)
        undoManager.redo()   // Refused while comparing
        #expect(undoManager.canRedo)
        #expect(!undoManager.canUndo)

        // Another action registered before the main queue runs again
        final class Marker { var undone = false }
        let marker = Marker()
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: marker) { $0.undone = true }
        undoManager.endUndoGrouping()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!marker.undone)
        #expect(undoManager.canUndo)
        model.endComparison()
    }

    @Test("If the image is no longer in the Trash, a warning is shown and nothing changes")
    func goneFromTrash() throws {
        try trashShownImage()
        try FileManager.default.removeItem(at: trash.url)   // Emptied from the Trash

        undoManager.undo()
        #expect(!FileManager.default.fileExists(atPath: folder.file("b.png").path))
        #expect(warnings.messages == [putBackFailed("b.png")])
        #expect(names == ["a.png", "c.png"])
    }

    @Test("While comparing, the image is put back and listed, but the comparison isn't left for it")
    func putBackWhileComparing() async throws {
        try trashShownImage()
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)   // Compared with the shown c.png
        #expect(model.isComparing)

        undoManager.undo()
        try await waitUntil { names.count == 3 }
        #expect(names == ["a.png", "b.png", "c.png"])
        #expect(model.isComparing)
        // A later reread doesn't jump to it either
        #expect(model.restoredImage == nil)
    }

    @Test("Redo waits while comparing or during a slideshow, and is still there afterwards")
    func redoWaitsLikeMoveToTrash() async throws {
        try trashShownImage()
        undoManager.undo()
        try await waitUntil { currentName == "b.png" }

        // While comparing: nothing is moved, and Redo is put back on its stack
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)   // Compared with the shown b.png
        #expect(model.isComparing)
        undoManager.redo()
        #expect(FileManager.default.fileExists(atPath: folder.file("b.png").path))
        #expect(model.isComparing)
        try await waitUntil { undoManager.canRedo }
        #expect(undoManager.canRedo)
        #expect(!undoManager.canUndo)   // The undo stack is left as it was
        model.endComparison()

        // During a slideshow too
        let b = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        model.select(model.files.firstIndex(of: b)!)
        model.startSlideshow()
        #expect(model.isSlideshowRunning)
        undoManager.redo()
        #expect(FileManager.default.fileExists(atPath: folder.file("b.png").path))
        try await waitUntil { undoManager.canRedo }
        #expect(undoManager.canRedo)
        model.stopSlideshow()

        // Once it's over, Redo moves it to the Trash
        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: folder.file("b.png").path))
        #expect(names == ["a.png", "c.png"])
    }

    @Test("Two Redos refused before either is put back both stay, in their order, and the undo stack is left as it was")
    func twoRefusedRedosStay() async throws {
        try trashShownImage()   // b.png
        undoManager.beginUndoGrouping()
        model.trash(folder.file("a.png"))
        undoManager.endUndoGrouping()
        undoManager.undo()   // a.png
        undoManager.undo()   // b.png
        try await waitUntil { names == ["a.png", "b.png", "c.png"] }
        // The redo stack holds Redo for a.png, then for b.png on top

        let c = try #require(model.files.first { $0.lastPathComponent == "c.png" })
        model.toggleCompare(c)
        #expect(model.isComparing)
        undoManager.redo()   // Both refused before the main queue runs the blocks that put them back
        undoManager.redo()
        try await waitUntil { !undoManager.canUndo && undoManager.canRedo }
        model.endComparison()

        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: folder.file("b.png").path))
        #expect(FileManager.default.fileExists(atPath: folder.file("a.png").path))
        undoManager.redo()
        #expect(!FileManager.default.fileExists(atPath: folder.file("a.png").path))
        #expect(!undoManager.canRedo)
    }

    @Test("A relative symbolic link moved to the Trash (where its target no longer resolves) is put back")
    func relativeLinkIsPutBack() throws {
        let other = try TemporaryFolder()
        try FileManager.default.createDirectory(at: other.file("shared"), withIntermediateDirectories: true)
        try other.writeImage("shared/pic.png")
        let link = other.file("pic.png")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "shared/pic.png")

        undoManager.beginUndoGrouping()
        model.trash(link)
        undoManager.endUndoGrouping()
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)

        undoManager.undo()
        #expect(warnings.messages.isEmpty)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == "shared/pic.png")
    }

    @Test("An image that isn't listed is recorded by its own identifier, so another file later in its Trash place isn't put back")
    func unlistedImageKeepsIdentifier() throws {
        let other = try TemporaryFolder()
        let x = try other.writeImage("x.png")
        undoManager.beginUndoGrouping()
        model.trash(x)   // Not in the listed folder (as for Redo of an image put back into a folder that isn't open)
        undoManager.endUndoGrouping()
        #expect(!FileManager.default.fileExists(atPath: x.path))

        // The Trash is emptied, and another file with the same name ends up in the same place
        let inTrash = try #require(try FileManager.default.subpathsOfDirectory(atPath: trash.url.path)
            .first { $0.hasSuffix("/x.png") })
        let place = trash.url.appendingPathComponent(inTrash)
        try FileManager.default.removeItem(at: place)
        try FileManager.default.copyItem(at: folder.file("a.png"), to: place)

        undoManager.undo()
        #expect(!FileManager.default.fileExists(atPath: x.path))
        #expect(warnings.messages == [putBackFailed("x.png")])
    }

    @Test("Moving to the Trash with no Trash location known registers no Undo")
    func noLocationNoUndo() throws {
        model.movesItemToTrash = { try FileManager.default.removeItem(at: $0); return nil }
        try trashShownImage()
        // (the empty group the test opened still counts as one to undo, but holds no action)
        #expect(undoManager.undoActionName.isEmpty)
    }
}

