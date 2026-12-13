import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// The list of images in a folder
@Suite("Folder listing")
struct FolderListingTests {
    @Test("Lists only supported images, by name (numbers in numeric order)")
    func listsSupportedImagesInNaturalOrder() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("img10.png")
        try folder.writeImage("img2.png")
        try folder.writeImage("img1.jpg", type: .jpeg)
        try folder.writeText("notes.txt", "memo")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["img1.jpg", "img2.png", "img10.png"])
    }

    @Test("Hidden files aren't listed")
    func excludesHiddenFiles() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("visible.png")
        try folder.writeImage(".hidden.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["visible.png"])
    }

    @Test("Folders with an image extension aren't listed")
    func excludesFolders() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("photo.png")
        try folder.makeFolder("album.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["photo.png"])
    }

    @Test("Images in subfolders aren't listed")
    func excludesImagesInSubfolders() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("top.png")
        try folder.makeFolder("sub")
        try folder.writeImage("sub/inner.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["top.png"])
    }

    @Test("A folder that doesn't exist can't be read (nil)")
    func missingFolderReturnsNil() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.imageFiles(in: folder.file("missing")) == nil)
    }

    @Test("The modification dates are read together with the list")
    func listsModificationDates() throws {
        let folder = try TemporaryFolder()
        let a = try folder.writeImage("a.png")
        let b = try folder.writeImage("b.png")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: a.path)

        let listing = try #require(ViewerModel.listFolder(folder.url))
        #expect(listing.files.map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(listing.dates.count == 2)
        let first = try #require(listing.files.first)
        let readDate = try #require(listing.dates[first])
        #expect(abs(readDate.timeIntervalSince(date)) < 1)
        #expect(listing.dates.keys.contains { $0.lastPathComponent == b.lastPathComponent })
    }

    @Test("Listed URLs equal the folder's own URLs, even for names with spaces, symbols and non-Latin letters")
    func listedURLsMatchFolderURLs() throws {
        let folder = try TemporaryFolder()
        // "café" is written decomposed (e + combining accent), as some apps save names
        let names = ["写真 1.png", "a#b.png", "100%.png", "cafe\u{301}.png", "plain.png"]
        for name in names { try folder.writeImage(name) }

        let listing = try #require(ViewerModel.listFolder(folder.url))
        let listed = Set(listing.files)
        let fromFolder = try FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil)
        #expect(listed == Set(fromFolder))
        #expect(listing.dates.count == names.count)
        #expect(listing.identifiers.count == names.count)
        for url in fromFolder {
            #expect(listing.files.contains(url))
            #expect(listing.dates[url] != nil)
        }
    }

    @MainActor
    @Test("An image with a non-Latin name and a space is selected when opened")
    func opensNonLatinName() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("写真 1.png")
        try folder.writeImage("写真 2.png")
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)

        #expect(model.open(url: folder.file("写真 2.png")))
        #expect(model.currentURL?.lastPathComponent == "写真 2.png")
        #expect(model.index == 1)
    }

    @Test("Symbolic links are listed only when named (opened through), and only when they point to an image file")
    func listsOnlyNamedSymbolicLinks() throws {
        let folder = try TemporaryFolder()
        let target = try folder.writeImage("b.png")
        try folder.writeImage("a.png")
        try folder.writeImage("d.png")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: folder.file("c.png"), withDestinationURL: target)
        try fm.createSymbolicLink(at: folder.file("e.png"), withDestinationURL: target)
        try folder.makeFolder("album")
        try fm.createSymbolicLink(at: folder.file("folder.png"), withDestinationURL: folder.file("album"))
        try fm.createSymbolicLink(at: folder.file("broken.png"), withDestinationURL: folder.file("missing.png"))

        // Without names, no links are listed (their targets aren't checked)
        let plain = try #require(ViewerModel.listFolder(folder.url))
        #expect(plain.files.map(\.lastPathComponent) == ["a.png", "b.png", "d.png"])

        // A named link is listed in name order, with its own identifier (ignoring letter case in the name);
        // links to folders and broken links aren't, even when named
        let listing = try #require(ViewerModel.listFolder(folder.url,
                                                          includingLinks: ["C.png", "folder.png", "broken.png"]))
        #expect(listing.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png", "d.png"])
        let link = try #require(listing.files.first { $0.lastPathComponent == "c.png" })
        let original = try #require(listing.files.first { $0.lastPathComponent == "b.png" })
        #expect(listing.dates[link] != nil)
        #expect(listing.identifiers[link] != nil)
        #expect(listing.identifiers[link] != listing.identifiers[original])
    }

    @MainActor
    @Test("An image opened through a symbolic link stays shown when the folder is reread")
    func symbolicLinkStaysAfterReread() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("a.png")
        let target = try folder.writeImage("b.png")
        try folder.writeImage("d.png")
        try FileManager.default.createSymbolicLink(at: folder.file("c.png"), withDestinationURL: target)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)

        #expect(model.open(url: folder.file("c.png")))
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "c.png")
        #expect(model.listedLinkNames == ["c.png"])
        model.applyFolderListing(ViewerModel.listFolder(folder.url, includingLinks: model.listedLinkNames))
        #expect(model.currentURL?.lastPathComponent == "c.png")
        #expect(model.files.count == 4)
    }

    @MainActor
    @Test("An image opened with its name in different letter case is listed once, at its place")
    func opensNameInDifferentCase() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("a.png")
        try folder.writeImage("photo.png")
        try folder.writeImage("z.png")
        // Only on case-insensitive disks (the usual setting) does the differently written name open the file
        guard FileManager.default.fileExists(atPath: folder.file("PHOTO.png").path) else { return }
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)

        #expect(model.open(url: folder.file("PHOTO.png")))
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "photo.png", "z.png"])
        #expect(model.index == 1)
    }
}
