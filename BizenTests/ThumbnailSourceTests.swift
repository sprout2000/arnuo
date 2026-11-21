import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// サムネイルの作り方（埋め込みの小さな画像を使うか、元の画像から作るか）
@Suite("Thumbnail source")
struct ThumbnailSourceTests {
    private func source(of url: URL) throws -> CGImageSource {
        try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    @Test("HEIC は、初めから元の画像からサムネイルを作る")
    func heicUsesFullImage() throws {
        let folder = try TemporaryFolder()
        // HEIC を書き出せない Mac では、このテストは確かめられないので飛ばす
        guard let url = try? folder.writeImage("photo.heic", type: .heic) else { return }
        #expect(Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("JPEG・PNG・GIF・TIFF は、埋め込みの小さな画像を使う",
          arguments: [("a.jpg", UTType.jpeg), ("b.png", .png), ("c.gif", .gif), ("d.tiff", .tiff)])
    func otherFormatsUseEmbeddedThumbnail(name: String, type: UTType) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, type: type)
        #expect(!Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("形式は拡張子ではなく中身で決める（中身が PNG なら、拡張子が .heic でも埋め込みの画像を使う）")
    func decidesByContent() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("mislabeled.heic", type: .png)
        #expect(!Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("HEIC のサムネイルは、元の大きさより小さく作られる（まるごと読み込む最後の手段に回らない）")
    func heicThumbnailIsSmall() async throws {
        let folder = try TemporaryFolder()
        guard let url = try? folder.writeImage("big.heic", width: 1200, height: 800, type: .heic) else { return }
        let thumbnail = try #require(await Thumbnailer.thumbnail(for: url, maxPixel: 200))
        let rep = try #require(thumbnail.representations.first)
        // HEIF は、ImageIO が整数分の 1 に縮めて読むので、上限（200）ちょうどにはならず、少し大きく
        // （この画像なら 1/3 の 400）なることがある。元の大きさ（1200）のままでなければよい
        let longest = max(rep.pixelsWide, rep.pixelsHigh)
        #expect(longest < 1200)
        #expect(longest <= 200 * 2)
    }
}
