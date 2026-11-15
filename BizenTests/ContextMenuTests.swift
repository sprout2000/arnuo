import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// サムネイルのコンテキストメニューの操作
@MainActor
@Suite("Context menu")
struct ContextMenuTests {
    /// テスト専用のクリップボード（ふだん使うクリップボードの中身を消さないように）
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("BizenTests-\(UUID().uuidString)"))
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }


    @Test("画像をコピーすると、クリップボードに画像が入る")
    func copyImageWritesImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        defer { pasteboard.releaseGlobally() }

        #expect(model.copyImage(url, to: pasteboard))
        let images = try #require(pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])
        #expect(images.count == 1)
    }

    @Test("コピーする画像は、EXIF の向きを反映した向きになる")
    func copyImageAppliesOrientation() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("rotated.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        defer { pasteboard.releaseGlobally() }

        model.copyImage(url, to: pasteboard)
        let image = try #require((pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first)
        let rep = try #require(image.representations.first)
        #expect(rep.pixelsWide == 20)
        #expect(rep.pixelsHigh == 40)
    }

    @Test("読めないファイルはコピーしない")
    func copyImageFailsForUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        defer { pasteboard.releaseGlobally() }

        #expect(!model.copyImage(url, to: pasteboard))
    }

    @Test("一覧にない画像は、ゴミ箱に移さない")
    func moveToTrashIgnoresFilesNotInList() throws {
        let folder = try TemporaryFolder()
        try folder.writeImage("a.png")
        let other = try folder.writeImage("b.png")
        let single = try TemporaryFolder()
        single.closesBeforeRemoval(model)   // 後片付けで、フォルダを消す前に画像を閉じる
        let only = try single.writeImage("only.png")
        withExtendedLifetime(single) {   // 確かめ終わるまで、フォルダを消さない
            model.open(url: only)   // 別のフォルダを開いておく
            model.moveToTrash(other)
            #expect(FileManager.default.fileExists(atPath: other.path))
        }
    }
}
