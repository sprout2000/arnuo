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


    /// コピー用の PNG データを画像として読む
    private func bitmap(_ data: Data?) throws -> NSBitmapImageRep {
        // #require の中に #require を入れると展開できないので、2つに分ける
        let data = try #require(data)
        return try #require(NSBitmapImageRep(data: data))
    }

    @Test("画像をコピーすると、クリップボードに PNG の画像が入る")
    func copyImageWritesImage() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        defer { pasteboard.releaseGlobally() }

        // コピーは裏で行われるので、終わるのを待つ
        let copied = await withCheckedContinuation { continuation in
            model.copyImage(url, to: pasteboard) { continuation.resume(returning: $0) }
        }
        #expect(copied)
        let rep = try bitmap(pasteboard.data(forType: .png))
        #expect(rep.pixelsWide == 40)
        #expect(rep.pixelsHigh == 20)
        let images = try #require(pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])
        #expect(images.count == 1)   // ほかのアプリからも画像として読める
    }

    @Test("続けてコピーしたときは、あとの画像がクリップボードに残る")
    func copyImageKeepsLatest() async throws {
        let folder = try TemporaryFolder()
        let first = try folder.writeImage("a.png", width: 40, height: 20)
        let second = try folder.writeImage("b.png", width: 30, height: 30)
        defer { pasteboard.releaseGlobally() }

        model.copyImage(first, to: pasteboard)
        let copied = await withCheckedContinuation { continuation in
            model.copyImage(second, to: pasteboard) { continuation.resume(returning: $0) }
        }
        #expect(copied)
        let rep = try bitmap(pasteboard.data(forType: .png))
        #expect(rep.pixelsWide == 30)
    }

    @Test("コピーする画像は、EXIF の向きを反映した向きになる")
    func copyImageAppliesOrientation() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("rotated.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)

        let rep = try bitmap(ViewerModel.pngDataForCopy(at: url, quarterTurns: 0))
        #expect(rep.pixelsWide == 20)
        #expect(rep.pixelsHigh == 40)
    }

    @Test("コピーする画像は、Bizen の中で回した向きになる", arguments: [
        // (右に回した回数, 幅, 高さ, 元の左半分の赤がどこに来るか)
        (0, 40, 20, "left"), (1, 20, 40, "top"), (2, 40, 20, "right"), (3, 20, 40, "bottom"),
    ])
    func copyImageAppliesRotation(turns: Int, width: Int, height: Int, redSide: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeSplitImage("split.png", width: 40, height: 20)   // 左が赤、右が青

        let rep = try bitmap(ViewerModel.pngDataForCopy(at: url, quarterTurns: turns))
        #expect(rep.pixelsWide == width)
        #expect(rep.pixelsHigh == height)
        // 4つの区画（左上・右上・左下・右下）の真ん中の色が赤かどうか（NSBitmapImageRep は上が y = 0）
        func isRed(x: Int, y: Int) throws -> Bool {
            let color = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return color.redComponent > 0.5
        }
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let quadrants = [
            try isRed(x: w / 4, y: h / 4), try isRed(x: w * 3 / 4, y: h / 4),
            try isRed(x: w / 4, y: h * 3 / 4), try isRed(x: w * 3 / 4, y: h * 3 / 4),
        ]
        let expected: [String: [Bool]] = [
            "left": [true, false, true, false], "right": [false, true, false, true],
            "top": [true, true, false, false], "bottom": [false, false, true, true],
        ]
        #expect(quadrants == expected[redSide])
    }

    @Test("表示中の画像を右に回してからコピーすると、回した向きでコピーされる")
    func copyImageUsesCurrentRotation() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        defer { pasteboard.releaseGlobally() }

        model.open(url: url)
        model.rotateRight()
        // サムネイルのメニューと同じく、一覧に入っている URL を使う
        // （一覧の URL は /private/var/… のように、書き方が url と違うことがある）
        let current = try #require(model.currentURL)
        let copied = await withCheckedContinuation { continuation in
            model.copyImage(current, to: pasteboard) { continuation.resume(returning: $0) }
        }
        #expect(copied)
        let rep = try bitmap(pasteboard.data(forType: .png))
        #expect(rep.pixelsWide == 20)
        #expect(rep.pixelsHigh == 40)
    }

    @Test("読めないファイルはコピーしない")
    func copyImageFailsForUnreadableFile() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        defer { pasteboard.releaseGlobally() }

        #expect(ViewerModel.pngDataForCopy(at: url, quarterTurns: 0) == nil)
        let copied = await withCheckedContinuation { continuation in
            model.copyImage(url, to: pasteboard) { continuation.resume(returning: $0) }
        }
        #expect(!copied)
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
