import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// 下部ツールバーと Exif 情報の表示用の文字列
@Suite("Formatting")
struct FormattingTests {
    // MARK: - 形式の名前

    @Test("形式の名前は、ファイルの中身から決める（拡張子と中身が違っても正しく出る）")
    func formatNameFollowsContent() throws {
        let folder = try TemporaryFolder()
        // 中身は PNG なのに、拡張子は .jpg
        let url = try folder.writeImage("mislabeled.jpg", type: .png)
        #expect(ImageInfo.formatName(of: url) == "PNG")
    }

    @Test("JPEG と TIFF は、拡張子の書き方にかかわらず同じ名前にする")
    func formatNameNormalizesJPEGAndTIFF() throws {
        let folder = try TemporaryFolder()
        #expect(ImageInfo.formatName(of: try folder.writeImage("a.jpg", type: .jpeg)) == "JPEG")
        #expect(ImageInfo.formatName(of: try folder.writeImage("b.tif", type: .tiff)) == "TIFF")
    }

    @Test("ImageIO で扱えない SVG は、拡張子から名前を決める")
    func formatNameForSVGUsesExtension() throws {
        let folder = try TemporaryFolder()
        #expect(ImageInfo.formatName(of: try folder.writeText("icon.svg", minimalSVG)) == "SVG")
    }

    @Test("JPEG XL の拡張子は「JPEG XL」と表示する")
    func formatNameForJPEGXL() throws {
        let folder = try TemporaryFolder()
        // 中身の読めないファイルでも、拡張子から名前を決める
        #expect(ImageInfo.formatName(of: try folder.writeText("photo.jxl", "dummy")) == "JPEG XL")
    }

    @Test("JPEG XL は「開く」の画面で選べる種類に入っている")
    func jpegXLIsSelectable() {
        let identifiers = ViewerModel.supportedTypes.map(\.identifier)
        #expect(identifiers.contains("public.jpeg-xl"))
    }

    // MARK: - Exif の値

    @Test("1 秒未満の露出時間は分数で表す",
          arguments: [(1.0 / 250, "1/250 s"), (1.0 / 60, "1/60 s"), (0.5, "1/2 s")])
    func shortExposureIsFraction(seconds: Double, expected: String) {
        #expect(ExifRow.exposure(seconds) == expected)
    }

    @Test("1 秒以上の露出時間は秒数で表す")
    func longExposureIsSeconds() {
        #expect(ExifRow.exposure(2) == ExifRow.number(2, digits: 1) + " s")
    }

    @Test("数値は、小数点以下の不要な 0 を省く")
    func numberDropsTrailingZeros() {
        // 小数点の記号はシステムの言語で変わるので、桁数で確かめる
        #expect(ExifRow.number(2.0, digits: 1) == "2")
        #expect(ExifRow.number(2.8, digits: 1).count == 3)          // 例: "2.8"
        #expect(ExifRow.number(2.85, digits: 1).count == 3)         // 小数点以下 1 桁まで
    }
}
