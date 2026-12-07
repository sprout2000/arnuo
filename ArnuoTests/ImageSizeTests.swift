import Foundation
import CoreGraphics
import Testing
@testable import Arnuo

/// 画像の実寸を、情報の表示・保存とサイズ変更・表示で同じように求めること
@Suite("Image size")
@MainActor
struct ImageSizeTests {
    @Test("ふつうの画像は、幅と高さをそのまま返す")
    func plainImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 40)
        #expect(size.height == 20)
    }

    @Test("EXIF の向きが 90° 回転（5〜8）のときだけ、幅と高さを入れ替える")
    func orientedSize() {
        for orientation in 1...8 {
            let size = ImageSize.oriented(width: 40, height: 30, orientation: orientation)
            let swapped = orientation >= 5
            #expect(size.width == (swapped ? 30 : 40))
            #expect(size.height == (swapped ? 40 : 30))
        }
    }

    @Test("ICO は、先頭ではなく、いちばん大きい画像の大きさ")
    func iconUsesLargestImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 64)
        #expect(size.height == 64)
    }

    @Test("ICO の情報欄・サイズ変更・表示の大きさがそろう")
    func iconSizesAgree() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let info = try #require(await ImageInfo.load(url).pixelSize)
        let export = try #require(ViewerModel.exportSize(of: url, quarterTurns: 0))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(info.width == export.width && info.height == export.height)
        #expect(Int(decoded.size.width) == export.width && Int(decoded.size.height) == export.height)
    }

    @Test("SVG は、ImageIO の代わりに NSImage で大きさを求める")
    func svgUsesNSImage() throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("a.svg", svg)
        #expect(ImageSize.propertiesSize(of: url) == nil)
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 120)
        #expect(size.height == 80)
    }

    @Test("情報欄は、1 回開いたファイルから形式と大きさを読む（PNG）")
    func infoReadsFormatAndSizeTogether() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 30, height: 10)
        let info = await ImageInfo.load(url)
        #expect(info.format == "PNG")
        let size = try #require(info.pixelSize)
        #expect(size.width == 30 && size.height == 10)
    }

    @Test("ImageIO で読めない SVG も、情報欄に形式と大きさが出る")
    func infoForSVG() async throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("a.svg", svg)
        let info = await ImageInfo.load(url)
        #expect(info.format == "SVG")
        let size = try #require(info.pixelSize)
        #expect(size.width == 120 && size.height == 80)
    }

    @Test("読めないファイルは nil")
    func unreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        #expect(ImageSize.pixelSize(of: url) == nil)
    }
}

/// 描き込み用のビットマップの作り方（回す・白に重ねる・縮める・編集で共通）
@Suite("Bitmap context")
struct BitmapContextTests {
    @Test("RGB の画像は、その色空間のまま描く")
    func keepsRGBColorSpace() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        #expect(image.drawingColorSpace.name == CGColorSpace.displayP3)
    }

    @Test("グレーの画像は、sRGB で描く")
    func grayUsesSRGB() throws {
        let gray = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try #require(context.makeImage())
        #expect(image.drawingColorSpace.name == CGColorSpace.sRGB)
    }

    @Test("指定した大きさと透明の扱いで作る")
    func makesContextWithSizeAndAlpha() throws {
        let image = try TestImage.make(width: 10, height: 5)
        let context = try #require(image.makeBitmapContext(width: 30, height: 20, alpha: .noneSkipLast))
        #expect(context.width == 30 && context.height == 20)
        #expect(context.alphaInfo == .noneSkipLast)
    }
}
