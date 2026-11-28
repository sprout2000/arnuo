import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 名前を付けて保存・画像のサイズ変更
@Suite("Export")
struct ExportTests {
    /// 書き出した画像の大きさと種類、EXIF の向き
    private func info(of url: URL) throws -> (width: Int, height: Int, type: String, orientation: Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require(props[kCGImagePropertyPixelWidth] as? Int)
        let height = try #require(props[kCGImagePropertyPixelHeight] as? Int)
        let type = try #require(CGImageSourceGetType(source) as String?)
        return (width, height, type, props[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    // MARK: - 書き出し

    @Test("別の形式で保存できる（PNG → JPEG）")
    func convertsFormat() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 40, height: 20)
        let destination = folder.file("a.jpg")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .jpeg))
        let result = try info(of: destination)
        #expect(result.width == 40 && result.height == 20)
        #expect(result.type == UTType.jpeg.identifier)
    }

    @Test("サイズ変更では、長い辺が指定の大きさになり、縦横の比は保たれる")
    func resizesToLongestSide() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("large.png", width: 400, height: 200)
        let destination = folder.file("small.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 100, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 100 && result.height == 50)
    }

    @Test("SVG も、縮めてから回して保存する（ImageIO で読めない形式）")
    func resizesAndRotatesSVG() throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let source = try folder.writeText("a.svg", svg)
        let destination = folder.file("a.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 1, maxPixel: 60, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 40 && result.height == 60)
    }

    @Test("ICO は、中のいちばん大きい画像の大きさで保存する（サイズ変更の画面と同じ）")
    func exportsLargestIconImage() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let destination = folder.file("app.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .png))
        let result = try info(of: destination)
        let expected = try #require(ViewerModel.exportSize(of: source, quarterTurns: 0))
        #expect(result.width == expected.width && result.height == expected.height)
        #expect(result.width == 64)
    }

    @Test("回して見ている画像は、その向きで保存する")
    func appliesViewRotation() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 40, height: 20)
        let destination = folder.file("rotated.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 1, maxPixel: nil, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 20 && result.height == 40)
    }

    @Test("EXIF で回転させる写真は、見た目どおりの向きの画像にして、向きの情報は「そのまま」にする")
    func appliesExifOrientation() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let destination = folder.file("upright.jpg")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .jpeg))
        let result = try info(of: destination)
        #expect(result.width == 20 && result.height == 40)
        #expect(result.orientation == 1)
    }

    @Test("元のファイルに上書きして保存できる")
    func overwritesSourceFile() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 400, height: 200)
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 100, to: source, format: .png))
        let result = try info(of: source)
        #expect(result.width == 100 && result.height == 50)
        // 書き出しに使った一時ファイルは残らない
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(names == ["a.png"])
    }

    @Test("読めないファイルは保存できない")
    func failsForUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeText("broken.png", "dummy")
        let destination = folder.file("out.png")
        #expect(!ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .png))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    // MARK: - 形式と名前

    @Test("元の画像に合う形式を選ぶ（そのまま書き出せない形式は PNG）")
    func matchingFormat() throws {
        let folder = try TemporaryFolder()
        #expect(ExportFormat.matching(try folder.writeImage("a.png", type: .png)) == .png)
        #expect(ExportFormat.matching(try folder.writeImage("b.jpg", type: .jpeg)) == .jpeg)
        #expect(ExportFormat.matching(try folder.writeImage("c.tif", type: .tiff)) == .tiff)
        #expect(ExportFormat.matching(try folder.writeImage("d.gif", type: .gif)) == .png)
        #expect(ExportFormat.matching(try folder.writeImage("e.bmp", type: .bmp)) == .png)
    }

    @Test("保存の画面に出す名前。サイズ変更では大きさを付ける")
    func exportFileName() {
        let url = URL(fileURLWithPath: "/tmp/photo.png")
        #expect(ViewerModel.exportFileName(for: url, format: .jpeg, size: nil) == "photo.jpg")
        #expect(ViewerModel.exportFileName(for: url, format: .png, size: (1280, 853)) == "photo-1280x853.png")
    }

    // MARK: - サイズ変更の計算

    @Test("幅か高さを決めると、縦横の比を保ってもう一方が決まる")
    func keepsAspectRatio() {
        let original = (width: 1920, height: 1280)
        #expect(ViewerModel.resizedHeight(forWidth: 960, original: original) == 640)
        #expect(ViewerModel.resizedWidth(forHeight: 320, original: original) == 480)
        // 小さくしすぎても 1 ピクセルは残す
        #expect(ViewerModel.resizedHeight(forWidth: 1, original: original) == 1)
    }

    @Test("サイズ変更の元の大きさは、EXIF の向きと表示上の回転を反映する")
    func exportSizeReflectsOrientation() throws {
        let folder = try TemporaryFolder()
        let photo = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let size = try #require(ViewerModel.exportSize(of: photo, quarterTurns: 0))
        #expect(size.width == 20 && size.height == 40)
        let rotated = try #require(ViewerModel.exportSize(of: photo, quarterTurns: 1))
        #expect(rotated.width == 40 && rotated.height == 20)
    }
}
