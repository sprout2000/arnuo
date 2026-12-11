import Foundation
import Testing
@testable import Arnuo

/// 編集中の元のファイル（名前を変えられたり、削除されたりしても保存できるように）
@Suite("Original file")
struct OriginalFileTests {
    @Test("名前を変えても、移動しても、今の場所が分かる")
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

    @Test("削除されても、開いたままの中身から画像を保存できる")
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

    @Test("同じ名前の別のファイルに置き換わったら、編集を始めたときの中身を使う")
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

    @Test("ディスクを取り出すときは、中身を写してから閉じ、そのあとも保存できる")
    func releasesBeforeUnmount() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let original = OriginalFile(url: url)
        let volume = try #require((try url.resourceValues(forKeys: [.volumeURLKey])).volume)

        #expect(!original.release(ifOn: URL(fileURLWithPath: "/Volumes/NotThisOne")))   // ほかのディスクなら閉じない
        #expect(original.release(ifOn: volume))
        #expect(!original.release(ifOn: volume))   // 2 回目は何もしない

        let source = try #require(original.readableURL())
        #expect(!source.isTemporary)   // 写しは OriginalFile が持ち、なくなるときに消す
        #expect(source.url != url)
        let destination = folder.file("edited.png")
        #expect(EditRenderer.export(from: source.url, settings: EditSettings(), to: destination, format: .png))
    }
}
