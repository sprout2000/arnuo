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
}
