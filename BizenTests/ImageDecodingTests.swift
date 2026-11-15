import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 画像の読み込み・サムネイル・ICO
@Suite("Image decoding")
struct ImageDecodingTests {
    @Test("ふつうの画像は、元の大きさのまま読み込む")
    func decodesAtFullSize() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(!decoded.isReduced)
    }

    @Test("EXIF で 90° 回転させる写真は、見た目どおりに幅と高さを入れ替える", arguments: [5, 6, 7, 8])
    func swapsSizeForRotatedOrientation(orientation: Int) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("rotated.jpg", width: 40, height: 20,
                                        type: .jpeg, orientation: orientation)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 20, height: 40))
    }

    @Test("EXIF で回転させない向きなら、幅と高さはそのまま", arguments: [1, 2, 3, 4])
    func keepsSizeForUnrotatedOrientation(orientation: Int) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("upright.jpg", width: 40, height: 20,
                                        type: .jpeg, orientation: orientation)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
    }

    @Test("上限より大きい画像は縮小して読み込み、実寸は元の大きさのまま保つ")
    func reducesLargeImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("large.png", width: 400, height: 200)

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 100))
        #expect(decoded.isReduced)
        #expect(decoded.size == CGSize(width: 400, height: 200))   // 縮尺の計算は元の大きさで行う
        #expect(decoded.loadedPixelLength == 100)
    }

    @Test("上限より小さい画像は縮小しない")
    func doesNotReduceSmallImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("small.png", width: 40, height: 20)

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 100))
        #expect(!decoded.isReduced)
    }

    @Test("読めないファイルは nil")
    func undecodableFileReturnsNil() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        #expect(CanvasView.decodeImage(at: url) == nil)
    }

    // MARK: - ICO

    @Test("ICO は、入っている中でいちばん大きい画像を選ぶ")
    func picksLargestIconImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))

        let index = Thumbnailer.largestImageIndex(of: source, url: url)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 64)
    }

    @Test("ICO・ICNS 以外は、先頭の画像（0 番）を使う")
    func otherFormatsUseFirstImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(Thumbnailer.largestImageIndex(of: source, url: url) == 0)
    }

    // MARK: - サムネイル

    @Test("サムネイルは、長い辺が上限以下の大きさで作る")
    func thumbnailIsSmall() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.png", width: 1000, height: 500)

        let thumbnail = try #require(await Thumbnailer.thumbnail(for: url))
        #expect(max(thumbnail.size.width, thumbnail.size.height) <= Thumbnailer.defaultMaxPixel)
    }
}
