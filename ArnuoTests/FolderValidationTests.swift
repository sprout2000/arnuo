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

    /// A whole second, which setting the date on a replacement keeps exactly (finer parts may be rounded)
    private let sameDate = Date(timeIntervalSince1970: 1_700_000_000)

    /// Opens a.png with c.png dated `sameDate`, and waits until both listed images are checked
    private func openWithCheckedImages() async throws -> URL {
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: folder.file("c.png").path)
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 && model.validatedFiles.count == 2 }
        #expect(model.validatedFiles.count == 2)
        return try #require(model.files.first { $0.lastPathComponent == "c.png" })
    }

    /// Puts a new file (so a new identifier) in c.png's place with the same date, as `ditto` or `rsync -a` do
    private func replaceWithSameDate(_ c: URL, readable: Bool) throws {
        let source = folder.url.appendingPathComponent("replacement.tmp")
        if readable {
            try folder.writeImage("replacement.tmp")   // Saved as PNG whatever the extension
        } else {
            try Data("not an image".utf8).write(to: source)
        }
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: source.path)
        _ = try FileManager.default.replaceItemAt(c, withItemAt: source)
    }

    @Test("A file that replaces an image under the same name and date is checked again, and removed if it can't be read")
    func sameDateReplacementIsChecked() async throws {
        let c = try await openWithCheckedImages()
        try replaceWithSameDate(c, readable: false)
        let listing = try #require(ViewerModel.listFolder(folder.url))
        #expect(listing.dates[c] == model.modificationDates[c])
        #expect(listing.identifiers[c] != model.fileIdentifiers[c])

        model.applyFolderListing(listing)
        try await waitUntil { model.files.count == 1 }
        #expect(names == ["a.png"])
    }

    @Test("A same-date replacement is checked also when the same reread sees another change")
    func sameDateReplacementIsCheckedAmongOtherChanges() async throws {
        let c = try await openWithCheckedImages()
        try replaceWithSameDate(c, readable: false)
        try folder.writeImage("d.png")   // Added at the same time, so the list changes too

        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        try await waitUntil { names == ["a.png", "d.png"] }
        #expect(names == ["a.png", "d.png"])
    }

    @Test("A removed image is listed again when a readable file replaces it with the same date")
    func restoredSameDateFileIsListedAgain() async throws {
        let c = try await openWithCheckedImages()
        try replaceWithSameDate(c, readable: false)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        try await waitUntil { model.files.count == 1 }
        #expect(model.rejectedFiles[c] != nil)

        // The original is restored (e.g. from a backup) with its date
        try replaceWithSameDate(c, readable: true)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(names == ["a.png", "c.png"])
        #expect(model.rejectedFiles[c] == nil)
        try await waitUntil { model.validatedFiles[c] != nil }
        #expect(names == ["a.png", "c.png"])
        #expect(model.validatedFiles[c]?.date == sameDate)
    }

    @Test("A removed image restored with the same date is listed again when another image of the folder is opened",
          arguments: [false, true])
    func restoredSameDateFileIsListedAgainOnOpen(inBackground: Bool) async throws {
        let c = try await openWithCheckedImages()
        try replaceWithSameDate(c, readable: false)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        try await waitUntil { model.files.count == 1 }
        #expect(model.rejectedFiles[c] != nil)

        // The original is restored with its date, and another image of the folder is opened before a reread (which
        // would find the replacement). Opening it lists the folder and records the new identifier, so it has to tell
        // the replacement then: the reread after it would see nothing changed. A network folder shows the opened image
        // alone first, which mustn't lose the removed image's identifier either
        try replaceWithSameDate(c, readable: true)
        try folder.writeImage("d.png")
        model.listsFolderInBackground = { _ in inBackground }
        model.open(url: folder.file("d.png"))
        try await waitUntil { names == ["a.png", "c.png", "d.png"] }
        #expect(names == ["a.png", "c.png", "d.png"])
        #expect(model.rejectedFiles[c] == nil)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        try await waitUntil { model.validatedFiles[c] != nil }
        #expect(names == ["a.png", "c.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("A removed image opened again under a name in another letter case is listed again, also after a reread")
    func rejectedImageReopenedInOtherCaseIsListed() async throws {
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 }
        // c.png is removed from the list, as when it couldn't be moved to the Trash
        let listing = try #require(ViewerModel.listFolder(folder.url))
        let c = try #require(listing.files.first { $0.lastPathComponent == "c.png" })
        model.rejectedFiles[c] = listing.dates[c] ?? .distantPast
        model.applyFolderListing(listing)
        #expect(names == ["a.png"])

        // Typed by hand as C.png (the same file on the usual case-insensitive disks)
        model.open(url: folder.file("C.png"))
        #expect(model.rejectedFiles[c] == nil)
        #expect(names == ["a.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "c.png")

        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(names == ["a.png", "c.png"])
    }

    @Test("A removed image opened again under a name in another letter case is listed again even before the folder is listed")
    func rejectedImageReopenedInOtherCaseIsClearedRightAway() async throws {
        // Only on case-insensitive disks (the usual setting) does the differently written name open the file
        guard FileManager.default.fileExists(atPath: folder.file("C.png").path) else { return }
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 2 }
        let listing = try #require(ViewerModel.listFolder(folder.url))
        let c = try #require(listing.files.first { $0.lastPathComponent == "c.png" })
        model.rejectedFiles[c] = listing.dates[c] ?? .distantPast
        model.applyFolderListing(listing)
        #expect(names == ["a.png"])

        // A network folder: the opened image is shown alone while the folder is listed (or if listing it fails)
        model.listsFolderInBackground = { _ in true }
        model.open(url: folder.file("C.png"))
        #expect(model.rejectedFiles[c] == nil)

        // Once the folder is read, it's listed under the name on disk
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(names == ["a.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("On a case-sensitive disk, opening an image doesn't list again a removed file differing only in letter case")
    func otherFileInOtherCaseStaysRemoved() {
        // The listed paths don't exist, so the check of the shown image finds it missing afterward: note that warning
        // instead of showing a dialog that stops the test run
        _ = noteWarnings()
        // A listing as a case-sensitive folder gives it: C.png was opened, and while the folder was being listed it was
        // renamed to d.png. c.png is another file, removed from the list before
        let dir = URL(fileURLWithPath: "/Volumes/Share/Photos")
        let a = dir.appendingPathComponent("a.png"), c = dir.appendingPathComponent("c.png")
        let d = dir.appendingPathComponent("d.png"), opened = dir.appendingPathComponent("C.png")
        let now = Date()
        model.rejectedFiles[c] = now
        let listing = FolderListing(files: [a, c, d], dates: [a: now, c: now, d: now],
                                    identifiers: [a: 1, c: 2, d: 3])
        model.applyOpenedListing(listing, opened: opened, checked: FileStamp(date: now, identifier: 3), caseSensitive: true,
                                 identifier: 3)
        #expect(model.rejectedFiles[c] != nil)
        #expect(model.currentURL == d)
        #expect(names == ["a.png", "d.png"])

        // Deleted instead: the opened image is shown alone with the others, c.png still left out
        model.applyOpenedListing(FolderListing(files: [a, c], dates: [a: now, c: now], identifiers: [a: 1, c: 2]),
                                 opened: opened, checked: FileStamp(date: now, identifier: 3), caseSensitive: true,
                                 identifier: 3)
        #expect(model.rejectedFiles[c] != nil)
        #expect(model.currentURL == opened)
        #expect(names == ["a.png", "C.png"])
    }

    @Test("An image shown alone because its folder couldn't be listed keeps the identifier and date read when it was opened")
    func imageShownAloneKeepsOpenedStamp() throws {
        let url = folder.file("a.png")
        let checked = ViewerModel.fileStamp(of: url)
        #expect(checked.identifier != nil)
        model.applyOpenedListing(nil, opened: url, checked: checked, caseSensitive: false)
        #expect(model.files == [url])
        #expect(model.fileIdentifiers[url] == checked.identifier)
        // So the check made when it was opened counts, and it isn't read again at once
        #expect(model.listedStamp(of: url) == checked)
        #expect(model.validatedFiles[url] == checked)
    }

    @Test("On a case-insensitive disk, an image opened in other letter case is found after it was saved over")
    func otherCaseFoundAfterSaveOver() {
        // The listed paths don't exist, so the check of the shown image finds it missing afterward: note that warning
        // instead of showing a dialog that stops the test run
        _ = noteWarnings()
        // C.png was opened (identifier 3); while the folder was being listed, c.png was saved over under a new identifier
        let dir = URL(fileURLWithPath: "/Volumes/Share/Photos")
        let a = dir.appendingPathComponent("a.png"), c = dir.appendingPathComponent("c.png")
        let now = Date()
        let listing = FolderListing(files: [a, c], dates: [a: now, c: now], identifiers: [a: 1, c: 4])
        model.applyOpenedListing(listing, opened: dir.appendingPathComponent("C.png"),
                                 checked: FileStamp(date: now, identifier: 3), caseSensitive: false, identifier: 3)
        #expect(names == ["a.png", "c.png"])
        #expect(model.currentURL == c)
    }

    @Test("On a case-insensitive disk, a removed image opened in other letter case is listed again without identifiers")
    func otherCaseListedAgainWithoutIdentifiers() {
        // The listed paths don't exist, so the check of the shown image finds it missing afterward: note that warning
        // instead of showing a dialog that stops the test run
        _ = noteWarnings()
        let dir = URL(fileURLWithPath: "/Volumes/Share/Photos")
        let a = dir.appendingPathComponent("a.png"), c = dir.appendingPathComponent("c.png")
        let now = Date()
        model.rejectedFiles[c] = now
        model.applyOpenedListing(FolderListing(files: [a, c], dates: [a: now, c: now]),
                                 opened: dir.appendingPathComponent("C.png"), checked: FileStamp(date: now),
                                 caseSensitive: false)
        #expect(model.rejectedFiles[c] == nil)
        #expect(names == ["a.png", "c.png"])
        #expect(model.currentURL == c)
    }

    /// Notes the warnings shown from now on, instead of showing them
    private func noteWarnings() -> WarningLog {
        let log = WarningLog()
        model.notesWarning = { log.messages.append($0) }
        return log
    }

    @Test("A damaged file that comes back under a deleted image's name and date is checked")
    func deletedImageReturningIsChecked() async throws {
        let c = try await openWithCheckedImages()
        try FileManager.default.removeItem(at: c)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(names == ["a.png"])
        #expect(model.validatedFiles[c] == nil)

        try Data("not an image".utf8).write(to: c)
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: c.path)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        try await waitUntil { names == ["a.png"] }
        #expect(names == ["a.png"])
    }

    @Test("Opening an image again doesn't count a file that replaced another with the same date as checked")
    func reopeningKeepsReplacementUnchecked() async throws {
        let c = try await openWithCheckedImages()
        try await Task.sleep(for: .milliseconds(1100))   // Past the window in which opening the same image is ignored
        try replaceWithSameDate(c, readable: false)
        model.open(url: folder.file("a.png"))   // Lists the folder, recording the new file under c.png's name
        try await waitUntil { names == ["a.png"] }
        #expect(names == ["a.png"])
    }

    @Test("A check of the shown image that read the file before it was replaced doesn't count for the new file")
    func staleCheckOfShownImageDoesNotCount() async throws {
        let warnings = noteWarnings()
        let c = try await openWithCheckedImages()
        model.next()
        #expect(model.currentURL == c)
        try await Task.sleep(for: .milliseconds(150))   // The check queued by moving to it finds it checked already

        // The next check of the shown image reads the old c.png, and its result is held until c.png is replaced
        let gate = CheckGate()
        model.checksImageToShow = { url in gate.firstCheck(of: url) }
        model.validatedFiles[c] = nil   // As if the background check hadn't reached it yet
        model.checkCurrentFile()
        try await waitUntil { gate.isHolding }
        #expect(gate.isHolding)
        try replaceWithSameDate(c, readable: false)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        gate.release()

        try await waitUntil { names == ["a.png"] }
        #expect(names == ["a.png"])
        #expect(model.validatedFiles[c] == nil)
        #expect(warnings.messages.filter { $0.contains("c.png") }.count == 1)   // Shown, so removed with a warning
    }

    @Test("A file that replaces the opened image while its network folder is listed is checked")
    func replacementWhileListingOpenedFolderIsChecked() async throws {
        let warnings = noteWarnings()
        model.listsFolderInBackground = { _ in true }
        let c = folder.file("c.png")
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: c.path)
        model.open(url: c)
        try replaceWithSameDate(c, readable: false)
        try await waitUntil { names == ["a.png"] }
        #expect(names == ["a.png"])
        // (b.png, not an image, may be shown next and warned about before the background check removes it)
        #expect(warnings.messages.filter { $0.contains("c.png") }.count == 1)
    }

    @Test("An image opened through a symbolic link in a network folder counts as checked while shown alone")
    func linkOpenedAloneCountsAsChecked() async throws {
        let other = try TemporaryFolder()
        try other.writeImage("target.png")
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: other.file("target.png").path)
        let link = folder.file("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other.file("target.png"))
        model.listsFolderInBackground = { _ in true }
        model.open(url: link)
        // Recorded as the listing will record it (the target's date), so it isn't read again before the listing
        #expect(model.modificationDates[link] == sameDate)
        #expect(model.validatedFiles[link] == model.listedStamp(of: link))
        try await waitUntil { model.files.count == 3 }
        let listed = try #require(model.currentURL)
        #expect(model.validatedFiles[listed] == model.listedStamp(of: listed))
    }

    @Test("Opening the shown image after it became unreadable removes it from the list")
    func openingUnreadableShownImageRemovesIt() async throws {
        let warnings = noteWarnings()
        let c = try await openWithCheckedImages()
        model.next()
        #expect(model.currentURL == c)
        try replaceWithSameDate(c, readable: false)

        #expect(!model.open(url: folder.file("c.png")))
        #expect(names == ["a.png"])
        #expect(model.rejectedFiles[c] != nil)
        #expect(warnings.messages.count == 1)
    }

    @Test("Move to Trash doesn't move a file that replaced the confirmed image before the folder was reread")
    func trashConfirmationChecksTheFileOnDisk() async throws {
        let c = try await openWithCheckedImages()
        let listedThen = model.listedFiles
        try replaceWithSameDate(c, readable: true)
        let now = ViewerModel.fileIdentifier(of: c)

        #expect(model.confirmedTrashTarget(of: c, listedThen: listedThen) == nil)
        #expect(model.fileIdentifiers[c] == now)
        // Confirmed again for the file now there: that one is moved
        #expect(model.confirmedTrashTarget(of: c, listedThen: model.listedFiles) == c)
    }

    @Test("Names swapped while Move to Trash is being confirmed aren't taken as a replacement, so the reread follows the swap")
    func trashConfirmationLeavesSwapToReread() async throws {
        let c = try await openWithCheckedImages()
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.rotations[c] = 1
        let listedThen = model.listedFiles
        // a.png and c.png swap names before the folder is reread
        let temporary = folder.file("swap.tmp")
        try FileManager.default.moveItem(at: a, to: temporary)
        try FileManager.default.moveItem(at: c, to: a)
        try FileManager.default.moveItem(at: temporary, to: c)

        // c.png now holds another listed image: not moved, and the listed identifiers are left for the reread
        #expect(model.confirmedTrashTarget(of: c, listedThen: listedThen) == nil)
        #expect(model.fileIdentifiers == listedThen.identifiers)
        // The reread follows the swap: c.png's image, now named a.png, keeps its rotation
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(model.rotations[a] == 1)
        #expect((model.rotations[c] ?? 0) == 0)
    }

    @Test("Moving an image to the Trash doesn't restart the content check")
    func trashDoesNotRestartCheck() async throws {
        try folder.writeImage("d.png")
        model.movesItemToTrash = { try FileManager.default.removeItem(at: $0); return nil }
        model.open(url: folder.file("a.png"))
        try await waitUntil { model.files.count == 3 && model.validatedFiles.count == 3 }
        let d = try #require(model.files.first { $0.lastPathComponent == "d.png" })
        let before = model.validationGeneration
        model.trash(d)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))   // The reread after the move
        #expect(names == ["a.png", "c.png"])
        #expect(model.validationGeneration == before)
    }

    @Test("Images not yet checked when the folder is moved are checked in its new location")
    func checkContinuesAfterFolderMove() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.writeImage("album/a.png")
        try root.writeImage("album/c.png")
        let c = root.file("album/c.png")
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: c.path)
        model.open(url: root.file("album/a.png"))
        try await waitUntil { model.validatedFiles.count == 2 }
        let listedC = try #require(model.files.first { $0.lastPathComponent == "c.png" })

        // c.png is replaced, and the reread records the new file; its check is cut short by the folder's move
        try replaceWithSameDate(listedC, readable: false)
        model.applyFolderListing(ViewerModel.listFolder(album))
        model.validationGeneration += 1
        try FileManager.default.moveItem(at: album, to: root.file("moved"))
        model.validateFilesInBackground()   // Reads the old location, which is gone

        try await waitUntil {
            model.currentURL?.deletingLastPathComponent().lastPathComponent == "moved" && names == ["a.png"]
        }
        #expect(names == ["a.png"])
    }

    @Test("A symbolic link's recorded identifier changes when another file replaces its target with the same date")
    func linkIdentifierFollowsTarget() throws {
        let other = try TemporaryFolder()
        try other.writeImage("target.png")
        let target = other.file("target.png")
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: folder.file("link.png"), withDestinationURL: target)
        let before = try #require(ViewerModel.listFolder(folder.url, includingLinks: ["link.png"]))
        let link = try #require(before.files.first { $0.lastPathComponent == "link.png" })
        #expect(ViewerModel.fileIdentifier(of: link) == before.identifiers[link])

        let replacement = other.file("replacement.tmp")
        try Data("not an image".utf8).write(to: replacement)
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: replacement.path)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: replacement)
        let after = try #require(ViewerModel.listFolder(folder.url, includingLinks: ["link.png"]))
        #expect(after.identifiers[link] != before.identifiers[link])
        #expect(after.dates[link] == before.dates[link])
        #expect(ViewerModel.fileIdentifier(of: link) == after.identifiers[link])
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

/// Holds the first check of the image to show after it has read the file (reporting it readable), until released.
/// Later checks read the file as usual
private final class CheckGate: @unchecked Sendable {
    private let lock = NSLock()
    private let released = DispatchSemaphore(value: 0)
    private var checks = 0
    private var holding = false

    var isHolding: Bool { lock.withLock { holding } }

    func firstCheck(of url: URL) -> Bool {
        let readable = ViewerModel.isReadableImage(url)
        let isFirst = lock.withLock {
            checks += 1
            holding = checks == 1
            return checks == 1
        }
        guard isFirst else { return readable }
        released.wait()
        lock.withLock { holding = false }
        return readable
    }

    func release() { released.signal() }
}

/// The warnings a test noted
@MainActor
private final class WarningLog {
    var messages: [String] = []
}
