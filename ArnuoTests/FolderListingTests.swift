import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// フォルダ内の画像の一覧
@Suite("Folder listing")
struct FolderListingTests {
    @Test("対応形式の画像だけを、名前順（数字は数として）に並べる")
    func listsSupportedImagesInNaturalOrder() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("img10.png")
        try folder.writeImage("img2.png")
        try folder.writeImage("img1.jpg", type: .jpeg)
        try folder.writeText("notes.txt", "memo")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["img1.jpg", "img2.png", "img10.png"])
    }

    @Test("隠しファイルは一覧に入れない")
    func excludesHiddenFiles() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("visible.png")
        try folder.writeImage(".hidden.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["visible.png"])
    }

    @Test("画像の拡張子が付いたフォルダは一覧に入れない")
    func excludesFolders() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("photo.png")
        try folder.makeFolder("album.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["photo.png"])
    }

    @Test("サブフォルダの中の画像は一覧に入れない")
    func excludesImagesInSubfolders() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("top.png")
        try folder.makeFolder("sub")
        try folder.writeImage("sub/inner.png")

        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["top.png"])
    }

    @Test("存在しないフォルダは読めない（nil）")
    func missingFolderReturnsNil() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.imageFiles(in: folder.file("missing")) == nil)
    }

    @Test("一覧と同時に、それぞれの更新日時も読む")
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
}

