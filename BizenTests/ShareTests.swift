import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 共有するファイル（回して見ているときは、回した向きのコピー）
@MainActor
@Suite("Share")
struct ShareTests {
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }

    /// 画像ファイルの EXIF の向き
    private func orientation(of url: URL) throws -> Int {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return props?[kCGImagePropertyOrientation] as? Int ?? 1
    }

    /// 向きを反映した見た目の大きさ
    private func displayedSize(of url: URL) throws -> CGSize {
        try #require(CanvasView.decodeImage(at: url)).size
    }

    // MARK: - 向きの計算

    @Test("右に1回まわしたときの EXIF の向き", arguments: [
        (1, 6), (6, 3), (3, 8), (8, 1),   // 反転なし: 0° → 90° → 180° → 270° → 0°
        (2, 7), (7, 4), (4, 5), (5, 2),   // 左右反転を含む向き
    ])
    func rotatedOrientationOnce(from: Int, to: Int) {
        #expect(ViewerModel.rotatedOrientation(from, quarterTurns: 1) == to)
    }

    @Test("4回まわすと元の向きに戻る", arguments: 1...8)
    func rotatedOrientationFullTurn(orientation: Int) {
        #expect(ViewerModel.rotatedOrientation(orientation, quarterTurns: 4) == orientation)
        #expect(ViewerModel.rotatedOrientation(orientation, quarterTurns: 0) == orientation)
    }

    // MARK: - 回した向きのコピー

    @Test("JPEG は、向きの情報だけを書き換えてコピーする")
    func rotatedCopyOfJPEG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == "photo.jpg")   // 名前と形式はそのまま
        #expect(try orientation(of: copy) == 6)          // 右に 90°
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("もともと向きの情報がある JPEG は、その向きにさらに回した向きになる")
    func rotatedCopyOfOrientedJPEG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(try orientation(of: copy) == 3)   // 90° ＋ 90° ＝ 180°
        #expect(try displayedSize(of: copy) == CGSize(width: 40, height: 20))
    }

    @Test("PNG は、回した画像を PNG で書き出す")
    func rotatedCopyOfPNG() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("image.png", width: 40, height: 20)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 3, in: out.url))
        #expect(copy.lastPathComponent == "image.png")
        #expect(try orientation(of: copy) == 1)   // 画像そのものを回してある
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("PNG 以外の形式（GIF など）も、回した画像を PNG で書き出す")
    func rotatedCopyOfGIF() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("anime.gif", width: 40, height: 20, type: .gif)
        let out = try TemporaryFolder()

        let copy = try #require(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url))
        #expect(copy.lastPathComponent == "anime.png")
        #expect(try displayedSize(of: copy) == CGSize(width: 20, height: 40))
    }

    @Test("読めないファイルのコピーは作らない")
    func noRotatedCopyOfUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        let out = try TemporaryFolder()

        #expect(ViewerModel.makeRotatedCopy(of: url, quarterTurns: 1, in: out.url) == nil)
    }

    // MARK: - 共有するファイル

    @Test("画像を開いていないときは、共有するものがない")
    func noShareURLWithoutImage() {
        #expect(model.shareURL == nil)
    }

    @Test("回していないときは、元のファイルを共有する")
    func shareOriginalWhenNotRotated() throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        #expect(model.shareURL == model.currentURL)
    }

    @Test("回して見ているときは、回した向きのコピーを共有する")
    func shareRotatedCopy() async throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.jpg", width: 40, height: 20, type: .jpeg))
        model.rotateRight()

        // コピーは裏で作られるので、できるまで待つ（最大 5 秒）
        for _ in 0..<100 where model.shareURL == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        let shared = try #require(model.shareURL)
        #expect(shared != model.currentURL)
        #expect(shared.lastPathComponent == "a.jpg")
        #expect(try displayedSize(of: shared) == CGSize(width: 20, height: 40))

        // 4回まわして元の向きに戻すと、元のファイルを共有する
        model.rotateRight()
        model.rotateRight()
        model.rotateRight()
        #expect(model.shareURL == model.currentURL)
    }
}
