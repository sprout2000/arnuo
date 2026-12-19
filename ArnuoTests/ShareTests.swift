import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// The file to share (a rotated copy when rotated on screen)
@MainActor
@Suite("Share")
struct ShareTests {
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }

    /// An image file's EXIF orientation
    private func orientation(of url: URL) throws -> Int {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return props?[kCGImagePropertyOrientation] as? Int ?? 1
    }

    /// The displayed size with the orientation applied
    private func displayedSize(of url: URL) throws -> CGSize {
        try #require(CanvasView.decodeImage(at: url)).size
    }

    // MARK: - Orientation calculations

    @Test("The EXIF orientation after one turn to the right", arguments: [
        (1, 6), (6, 3), (3, 8), (8, 1),   // Without mirroring: 0° → 90° → 180° → 270° → 0°
        (2, 7), (7, 4), (4, 5), (5, 2),   // Orientations that include a horizontal mirror
    ])
    func rotatedOrientationOnce(from: Int, to: Int) {
        #expect(ViewerModel.rotatedOrientation(from, quarterTurns: 1) == to)
    }

    @Test("Four turns return to the original orientation", arguments: 1...8)
    func rotatedOrientationFullTurn(orientation: Int) {
        #expect(ViewerModel.rotatedOrientation(orientation, quarterTurns: 4) == orientation)
        #expect(ViewerModel.rotatedOrientation(orientation, quarterTurns: 0) == orientation)
    }

    // MARK: - Rotated copies

    @Test("JPEG is copied with only the orientation rewritten")
    func rotatedCopyOfJPEG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == "photo.jpg")   // The name and format stay the same
        #expect(try orientation(of: copy) == 6)          // 90° to the right
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("A JPEG that already has an orientation is rotated further from it")
    func rotatedCopyOfOrientedJPEG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(try orientation(of: copy) == 3)   // 90° + 90° = 180°
        #expect(try displayedSize(of: copy) == CGSize(width: 40, height: 20))
    }

    @Test("PNG is written as a rotated PNG")
    func rotatedCopyOfPNG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("image.png", width: 40, height: 20)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 3, in: out.url))
        #expect(copy.lastPathComponent == "image.png")
        #expect(try orientation(of: copy) == 1)   // The image itself is rotated
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("Formats other than PNG (such as GIF) are also written as a rotated PNG")
    func rotatedCopyOfGIF() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("anime.gif", width: 40, height: 20, type: .gif)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == "anime.png")
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("A rotated SVG is shared as a rotated PNG (ImageIO has no type for SVG)")
    func rotatedCopyOfSVG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("logo.svg", #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="red"/></svg>"#)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == "logo.png")
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("A photo whose extension says another format is copied named for what it holds",
          arguments: [("IMG_1.png", UTType.jpeg, "IMG_1.jpeg"), ("IMG_2.jpg", UTType.tiff, "IMG_2.tiff"),
                      ("IMG_3.JPG", UTType.jpeg, "IMG_3.JPG"), ("IMG_4.tif", UTType.tiff, "IMG_4.tif")])
    func rotatedCopyOfMislabeledPhoto(name: String, type: UTType, expected: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 40, height: 20, type: type)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == expected)
        #expect(try orientation(of: copy) == 6)   // Still only the orientation rewritten
    }

    @Test("No copy is made of an unreadable file")
    func noRotatedCopyOfUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        let out = try TemporaryFolder()

        #expect(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url) == nil)
    }

    @Test("A share copy that can't be made leaves no empty folder behind")
    func failedShareCopyRemovesItsFolder() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        let out = try TemporaryFolder()
        let shareFolder = out.url.appendingPathComponent("copy", isDirectory: true)

        #expect(ViewerModel.makeShareCopy(of: url, quarterTurns: 1, in: shareFolder) == nil)
        #expect(!FileManager.default.fileExists(atPath: shareFolder.path))
        // A copy that can be made stays in its folder
        let image = try folder.writeImage("a.png", width: 40, height: 20)
        let copy = try #require(ViewerModel.makeShareCopy(of: image, quarterTurns: 1, in: shareFolder))
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    // MARK: - The file to share

    @Test("Without an open image, there's nothing to share")
    func noShareURLWithoutImage() {
        #expect(model.shareURL == nil)
    }

    @Test("When not rotated, the original file is shared")
    func shareOriginalWhenNotRotated() throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        #expect(model.shareURL == model.currentURL)
    }

    @Test("When rotated on screen, a rotated copy is shared")
    func shareRotatedCopy() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.jpg", width: 40, height: 20, type: .jpeg))
        model.rotateRight()

        // The copy is made in the background, so wait until it's ready (up to 5 seconds)
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let shared = try #require(model.shareURL)
        #expect(shared != model.currentURL)
        #expect(shared.lastPathComponent == "a.jpg")
        #expect(try displayedSize(of: shared) == CGSize(width: 20, height: 40))

        // After four turns back to the original orientation, the original file is shared
        model.rotateRight()
        model.rotateRight()
        model.rotateRight()
        #expect(model.shareURL == model.currentURL)
    }

    @Test("After moving to another image, the earlier rotated copy is kept for a while (a share may still read it), then removed")
    func staleRotatedCopyIsRemovedLater() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.staleShareFileLifetime = 0.5
        model.open(url: try folder.writeImage("a.jpg", width: 40, height: 20, type: .jpeg))
        _ = try folder.writeImage("b.jpg", width: 40, height: 20, type: .jpeg)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        model.rotateRight()
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let copy = try #require(model.shareURL)
        #expect(copy != model.currentURL)

        model.next()
        #expect(model.currentURL?.lastPathComponent == "b.jpg")
        // Right after moving: no longer shared, but still on disk
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.shareURL == model.currentURL)
        #expect(FileManager.default.fileExists(atPath: copy.path))

        // Removed once the time is up
        for _ in 0..<100 where FileManager.default.fileExists(atPath: copy.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    /// Opens a.jpg to c.jpg (all landscape JPEGs) in a fresh folder
    private func openThreeImages() throws -> TemporaryFolder {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        for name in ["a.jpg", "b.jpg", "c.jpg"] {
            _ = try folder.writeImage(name, width: 40, height: 20, type: .jpeg)
        }
        model.open(url: folder.file("a.jpg"))
        return folder
    }

    /// Rotates the shown image and waits until its copy for sharing is ready (up to 5 seconds)
    private func rotateAndWaitForCopy() async throws -> URL {
        model.rotateRight()
        for _ in 0..<100 where model.shareURL == nil || model.shareURL == model.currentURL {
            try await Task.sleep(for: .milliseconds(50))
        }
        let copy = try #require(model.shareURL)
        #expect(copy != model.currentURL)
        return copy
    }

    @Test("Coming back to a rotated image uses its kept copy again instead of making another")
    func keptCopyIsReused() async throws {
        let folder = try openThreeImages()
        defer { withExtendedLifetime(folder) {} }
        let copy = try await rotateAndWaitForCopy()

        model.next()
        try await Task.sleep(for: .milliseconds(100))
        model.previous()
        #expect(model.currentURL?.lastPathComponent == "a.jpg")
        // Offered right away: it's checked afterwards in the background (the original may be on a server that
        // stopped answering), and found fine, it stays offered
        #expect(model.shareURL == copy)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.shareURL == copy)
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test("A kept copy removed from disk meanwhile isn't used again: a new one is made")
    func removedKeptCopyIsMadeAgain() async throws {
        let folder = try openThreeImages()
        defer { withExtendedLifetime(folder) {} }
        let copy = try await rotateAndWaitForCopy()

        model.next()
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.removeItem(at: copy.deletingLastPathComponent())
        model.previous()
        // Never offered: it's checked on the spot (it's on this Mac), not after the original's check
        #expect(model.shareURL != copy)
        try await waitForCopy(within: .seconds(5), other: copy)
        let shared = try #require(model.shareURL)
        #expect(shared != copy)
        #expect(shared != model.currentURL)
        #expect(FileManager.default.fileExists(atPath: shared.path))
    }

    @Test("A kept copy isn't used again if the original was rewritten in place with its date set back")
    func keptCopyOfRewrittenOriginalIsMadeAgain() async throws {
        let folder = try openThreeImages()
        defer { withExtendedLifetime(folder) {} }
        let copy = try await rotateAndWaitForCopy()
        let a = folder.file("a.jpg")

        model.next()
        try await Task.sleep(for: .milliseconds(100))
        // Another app rewrites a.jpg in place (same inode) with a portrait image, then sets its date back
        let date = try #require(try FileManager.default.attributesOfItem(atPath: a.path)[.modificationDate] as? Date)
        let inode = ViewerModel.fileIdentifier(of: a)
        let portrait = try TemporaryFolder()
        let data = try Data(contentsOf: try portrait.writeImage("p.jpg", width: 20, height: 40, type: .jpeg))
        let handle = try FileHandle(forWritingTo: a)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: a.path)
        #expect(ViewerModel.fileIdentifier(of: a) == inode)

        model.previous()
        try await waitForCopy(within: .seconds(5), other: copy)
        let shared = try #require(model.shareURL)
        #expect(shared != copy)
        #expect(try displayedSize(of: shared) == CGSize(width: 40, height: 20))
        // The out-of-date copy stays on disk until its time is up: a share such as AirDrop may still be reading it
        #expect(FileManager.default.fileExists(atPath: copy.path))

        // Moving away and back again uses the new copy, not the out-of-date one
        model.next()
        try await Task.sleep(for: .milliseconds(100))
        model.previous()
        #expect(model.shareURL == shared)
    }

    /// Waits until shareURL is a copy other than the given one (up to the given time)
    private func waitForCopy(within limit: Duration, other old: URL) async throws {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while clock.now < end, model.shareURL == nil || model.shareURL == model.currentURL || model.shareURL == old {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("Past the limit of kept copies, the oldest is removed early")
    func keptCopiesAreLimited() async throws {
        let folder = try openThreeImages()
        defer { withExtendedLifetime(folder) {} }
        model.maxStaleShareFiles = 1
        let first = try await rotateAndWaitForCopy()
        model.next()
        let second = try await rotateAndWaitForCopy()
        model.next()
        _ = try await rotateAndWaitForCopy()

        // Two copies are no longer current, and only one may be kept: the oldest (a.jpg's) is gone
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test("When the rotated image is overwritten, a new rotated copy is made")
    func shareRotatedCopyAfterOverwrite() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.jpg", width: 40, height: 20, type: .jpeg))
        model.rotateRight()
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let first = try #require(model.shareURL)

        // Overwritten by another app (the folder reread finds a new modification date)
        let url = try #require(model.currentURL)
        model.modificationDates[url] = Date().addingTimeInterval(60)
        for _ in 0..<100 where model.shareURL == nil || model.shareURL == first {
            try await Task.sleep(for: .milliseconds(50))
        }
        let second = try #require(model.shareURL)
        #expect(second != first)
        #expect(second != url)
    }

    @Test("When the rotated image is replaced by a file with the same date, a new rotated copy is made")
    func shareRotatedCopyAfterSameDateReplacement() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let original = try folder.writeImage("a.png", width: 40, height: 20)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: original.path)
        model.open(url: original)
        model.rotateRight()
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let first = try #require(model.shareURL)
        #expect(try displayedSize(of: first) == CGSize(width: 20, height: 40))

        // A copy that kept its date replaces it (only the file identifier tells them apart), and the folder is reread
        let replacement = try folder.writeImage("new.tmp", width: 60, height: 10)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: replacement.path)
        _ = try FileManager.default.replaceItemAt(original, withItemAt: replacement)
        model.applyFolderListing(ViewerModel.listFolder(folder.url))
        #expect(model.shareURL != first)   // The copy of the replaced file isn't shared
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let second = try #require(model.shareURL)
        #expect(try displayedSize(of: second) == CGSize(width: 10, height: 60))
    }
}
