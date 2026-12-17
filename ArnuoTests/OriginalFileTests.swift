import Foundation
import os
import Testing
@testable import Arnuo

/// The original file being edited (so the copy can be saved even if it's renamed or deleted)
@Suite("Original file")
struct OriginalFileTests {
    @Test("The current location is known after a rename or a move")
    func followsRenameAndMove() throws {
        let folder = try TemporaryFolder()
        let original = OriginalFile(url: try folder.writeImage("a.png"))
        try FileManager.default.moveItem(at: folder.file("a.png"), to: folder.file("b.png"))
        #expect(original.currentURL?.lastPathComponent == "b.png")

        let other = try folder.makeFolder("other")
        try FileManager.default.moveItem(at: folder.file("b.png"), to: other.appendingPathComponent("c.png"))
        #expect(original.currentURL?.lastPathComponent == "c.png")
        #expect(original.readableURL()?.isTemporary == false)
    }

    @Test("Even after deletion, the image can be saved from the open contents")
    func exportsAfterDeletion() throws {
        let folder = try TemporaryFolder()
        let original = OriginalFile(url: try folder.writeImage("a.png", width: 40, height: 20))
        try FileManager.default.removeItem(at: folder.file("a.png"))
        #expect(original.currentURL == nil)

        let source = try #require(original.readableURL())
        #expect(source.isTemporary)
        defer { try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent()) }
        let destination = folder.file("edited.png")
        #expect(EditRenderer.export(from: source.url, settings: EditSettings(), to: destination, format: .png))
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("If replaced by another file with the same name, the contents from when editing started are used")
    func ignoresReplacedFile() throws {
        let folder = try TemporaryFolder()
        let original = OriginalFile(url: try folder.writeImage("a.png", width: 40, height: 20))
        try FileManager.default.removeItem(at: folder.file("a.png"))
        try folder.writeImage("a.png", width: 10, height: 10)
        #expect(original.currentURL == nil)
        let source = try #require(original.readableURL())
        defer { try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent()) }
        #expect(source.isTemporary)
    }

    @Test("A copy made in the background beforehand is used when its disk is ejected")
    func usesPreparedCopyOnEject() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, settleTime: 0)   // Just written: copy it without waiting
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        original.makePreparedCopy()
        #expect(original.hasPreparedCopy)
        #expect(original.release(ifOn: volume) == .released)
        #expect(!original.hasPreparedCopy)   // Taken for the eject

        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)
        #expect(try Data(contentsOf: source.url) == Data(contentsOf: url))
    }

    @Test("A copy made beforehand isn't used if the file changed since: the eject copies it again")
    func copiesAgainIfChanged() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, settleTime: 0)   // Just written: copy it without waiting
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        original.makePreparedCopy()
        #expect(original.hasPreparedCopy)
        try appendInPlace(url)   // Changed in place (the open file sees it)

        #expect(original.release(ifOn: volume) == .released)
        let source = try #require(original.readableURL())
        #expect(try Data(contentsOf: source.url) == Data(contentsOf: url))
    }

    @Test("Copies of the original go in a folder of their own, which is cleared at launch (quitting while editing leaves them)")
    func copiesGoInTheirOwnFolder() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, settleTime: 0)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        original.makePreparedCopy()
        #expect(original.release(ifOn: volume) == .released)
        let source = try #require(original.readableURL())   // The copy made for the eject
        let root = OriginalFile.copiesRoot.standardizedFileURL.resolvingSymlinksInPath().path
        #expect(source.url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root + "/"))
        // This process's own folder, under $TMPDIR/ArnuoOriginals
        #expect(OriginalFile.copiesRoot.lastPathComponent == String(getpid()))
        #expect(OriginalFile.copiesRoot.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL)
    }

    @Test("An eject waits for a copy being made in the background to end and close its descriptor, then uses it")
    func ejectWaitsForCopyInProgress() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, settleTime: 0)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        // Pause the background copy after its first piece
        let paused = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            original.makePreparedCopy { paused.signal(); _ = resume.wait(timeout: .now() + 5) }
        }
        try #require(paused.wait(timeout: .now() + 5) == .success)

        // The eject, asked for meanwhile, doesn't go ahead while the copy still has the file open
        let result = OSAllocatedUnfairLock<OriginalFile.Release?>(initialState: nil)
        let ejected = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let release = original.release(ifOn: volume)
            result.withLock { $0 = release }
            ejected.signal()
        }
        Thread.sleep(forTimeInterval: 0.2)
        #expect(result.withLock { $0 } == nil)

        resume.signal()
        #expect(ejected.wait(timeout: .now() + 5) == .success)
        #expect(result.withLock { $0 } == .released)
        #expect(!original.hasPreparedCopy)   // Taken for the eject
        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)
        #expect(try Data(contentsOf: source.url) == Data(contentsOf: url))
    }

    @Test("When editing ends, a copy being made in the background stops, isn't kept, and no new one starts")
    func stoppingEndsCopyInProgress() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, copyRoot: try folder.makeFolder("copies"), settleTime: 0)

        original.makePreparedCopy { original.stopPreparing() }
        #expect(!original.hasPreparedCopy)
        #expect(try isEmpty(folder.file("copies")))   // The copy stopped part way was removed

        original.makePreparedCopy()
        #expect(!original.hasPreparedCopy)
    }

    @Test("A file changed too recently isn't copied ahead yet (a same-size rewrite could keep a coarse modification time)")
    func recentlyChangedFileWaits() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, settleTime: 10)

        let wait = try #require(original.makePreparedCopy())
        #expect(wait > 0 && wait <= 10)
        #expect(!original.hasPreparedCopy)

        // Once its last change is old enough, it's copied
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: url.path)
        #expect(original.makePreparedCopy() == nil)
        #expect(original.hasPreparedCopy)
    }

    @Test("A copy isn't kept if the file changed while it was being copied")
    func changeDuringCopyIsNotKept() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url, copyRoot: try folder.makeFolder("copies"), settleTime: 0)

        var changed = false
        original.makePreparedCopy {
            // Changed in place in the middle of the copy (the open file sees it). Only once, or the copy never ends
            guard !changed else { return }
            changed = (try? appendInPlace(url)) != nil
        }
        #expect(changed)
        #expect(!original.hasPreparedCopy)
        #expect(try isEmpty(folder.file("copies")))
    }

    @Test("Ending editing stops its original from being copied aside in the background")
    @MainActor
    func endingEditingStopsPreparing() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: url.path)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let session = EditSession(url: url, quarterTurns: 0)
        model.editSession = session

        model.endEditing(checksImage: false)
        session.original.makePreparedCopy()
        #expect(!session.original.hasPreparedCopy)
    }

    @Test("Editing starts copying the original aside only once the preview has loaded, so the two don't share the disk")
    @MainActor
    func preparesAfterPreviewLoads() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        #expect(!session.original.hasStartedPreparing)
        try await waitForPreview(session)
        #expect(session.original.hasStartedPreparing)
    }

    @Test("When its disk is ejected, the contents are copied before closing, and saving still works afterward")
    func releasesBeforeUnmount() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        #expect(original.release(ifOn: URL(fileURLWithPath: "/Volumes/NotThisOne")) == .notHeld)   // Not closed for another disk
        #expect(original.release(ifOn: volume) == .released)
        #expect(original.release(ifOn: volume) == .notHeld)   // The second time does nothing

        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)   // OriginalFile owns the copy and removes it when it goes away
        #expect(source.url != url)
        let destination = folder.file("edited.png")
        #expect(EditRenderer.export(from: source.url, settings: EditSettings(), to: destination, format: .png))
    }

    @Test("While a save reads it on its disk, the disk isn't released for ejecting, and it is once the save ends")
    func doesNotReleaseWhileReading() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        let destination = folder.file("edited.png")
        let saved = original.read { source -> Bool in
            // Its location on the disk (F_GETPATH gives /private/var for /var)
            #expect(source.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
            // An eject asked for in the middle of the save is refused, and the file stays where the save reads it
            #expect(original.release(ifOn: volume) == .busy)
            return EditRenderer.export(from: source, settings: EditSettings(), to: destination, format: .png)
        }
        #expect(saved == true)
        #expect(original.release(ifOn: volume) == .released)
    }

    @Test("A save reading a temporary copy (the original was deleted) doesn't hold the disk, and the copy is removed afterward")
    func readingTemporaryCopyDoesNotHoldDisk() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)
        try FileManager.default.removeItem(at: url)

        let copy = original.read { source -> URL in
            #expect(source.resolvingSymlinksInPath() != url.resolvingSymlinksInPath())
            #expect(FileManager.default.fileExists(atPath: source.path))
            #expect(original.release(ifOn: volume) == .released)
            return source
        }
        let used = try #require(copy)
        #expect(!FileManager.default.fileExists(atPath: used.path))
    }

    @Test("If the contents can't be copied aside, the disk isn't released, so the edits can still be saved")
    func doesNotReleaseWithoutCopy() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        // A folder for copies that can't be made (as when the startup disk is full)
        let original = OriginalFile(url: url, copyRoot: URL(fileURLWithPath: "/dev/null/copies"))
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        #expect(original.release(ifOn: volume) == .busy)
        // Still open at its location, so it can be saved from
        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)
        #expect(source.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
    }

    @Test("Opened through a link on another disk: ejecting the link's disk waits for a save, and isn't blocked otherwise")
    func linkDiskIsHeldWhileReading() throws {
        let folder = try TemporaryFolder()
        let target = try folder.writeImage("a.png", width: 40, height: 20)
        let links = folder.file("links")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let link = links.appendingPathComponent("a.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        // The link is on one disk and the image it points to on another
        let linkDisk = URL(fileURLWithPath: "/Volumes/LinkDisk"), imageDisk = URL(fileURLWithPath: "/Volumes/ImageDisk")
        let linksPath = links.resolvingSymlinksInPath().path
        let original = OriginalFile(url: link) { location in
            location.resolvingSymlinksInPath().path == linksPath ? linkDisk : imageDisk
        }

        let saved = original.read { source -> Bool in
            #expect(source == link)   // Read through the link
            #expect(original.release(ifOn: linkDisk) == .busy)
            #expect(original.release(ifOn: imageDisk) == .busy)
            return true
        }
        #expect(saved == true)
        // No save running: the link's disk can go (nothing is open on it), and the image's disk is released as before
        #expect(original.release(ifOn: linkDisk) == .notHeld)
        #expect(original.release(ifOn: imageDisk) == .released)
    }
}

/// Whether the folder has nothing in it (no copy was left behind)
private func isEmpty(_ folder: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty
}
