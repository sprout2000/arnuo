import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// RAW のプレビュー画像を先に表示する仕組み。
/// テストで RAW のファイルは作れないので、RAW ではないファイルにプレビューを使わないことを確かめる
@Suite("RAW preview")
struct RawPreviewTests {
    @Test("RAW ではない画像には、プレビューを使わない", arguments: [
        ("a.png", UTType.png), ("b.jpg", UTType.jpeg), ("c.tif", UTType.tiff)
    ])
    func nonRawImageHasNoPreview(name: String, type: UTType) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 2000, height: 1000, type: type)
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
    }

    @Test("拡張子が RAW でも、中身が RAW でなければプレビューを使わない")
    func mislabeledRawHasNoPreview() throws {
        let folder = try TemporaryFolder()
        // 中身は PNG なのに、拡張子は .dng
        let url = try folder.writeImage("photo.dng", width: 2000, height: 1000, type: .png)
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
        // ふつうの読み込みでは、中身どおり PNG として表示できる
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 2000, height: 1000))
    }

    @Test("読めないファイルには、プレビューを使わない")
    func unreadableFileHasNoPreview() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("broken.cr2", "dummy")
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
    }
}
