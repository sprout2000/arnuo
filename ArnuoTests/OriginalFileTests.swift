import Foundation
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

    @Test("When its disk is ejected, the contents are copied before closing, and saving still works afterward")
    func releasesBeforeUnmount() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        #expect(!original.release(ifOn: URL(fileURLWithPath: "/Volumes/NotThisOne")))   // Not closed for another disk
        #expect(original.release(ifOn: volume))
        #expect(!original.release(ifOn: volume))   // The second time does nothing

        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)   // OriginalFile owns the copy and removes it when it goes away
        #expect(source.url != url)
        let destination = folder.file("edited.png")
        #expect(EditRenderer.export(from: source.url, settings: EditSettings(), to: destination, format: .png))
    }
}
