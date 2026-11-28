import Foundation
import Testing
@testable import Bizen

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

    @Test("読めないファイルは nil")
    func unreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        #expect(ImageSize.pixelSize(of: url) == nil)
    }
}
