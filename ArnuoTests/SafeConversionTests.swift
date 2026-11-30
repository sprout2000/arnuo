import CoreGraphics
import Foundation
import Testing
@testable import Arnuo

/// 小数を整数にするところで、壊れたファイルの極端な値でもアプリが落ちないこと
@Suite("Safe conversion")
struct SafeConversionTests {
    // MARK: - 大きさ

    @Test("ふつうの大きさは丸めた整数になる")
    func normalSizeIsRounded() throws {
        let size = try #require(CGSize(width: 99.6, height: 20.2).integerPixelSize)
        #expect(size.width == 100)
        #expect(size.height == 20)
    }

    @Test("無限大・NaN・Int に収まらない値・0 以下は nil（落ちない）",
          arguments: [CGSize(width: CGFloat.infinity, height: 10), CGSize(width: 10, height: CGFloat.nan),
                      CGSize(width: 1e40, height: 1e40), CGSize(width: -CGFloat.infinity, height: 10),
                      CGSize(width: 0, height: 10), CGSize(width: 10, height: -5)])
    func invalidSizeIsNil(size: CGSize) {
        #expect(size.integerPixelSize == nil)
    }

    @Test("大きさが極端な SVG でも、大きさを調べたときに落ちない")
    func hugeSVGDoesNotCrash() async throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="1e40" height="1e40"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("huge.svg", svg)
        // macOS がどんな大きさとして読むかは分からないので、落ちないことと、出てきた値が正であることだけ確かめる
        if let size = ViewerModel.exportSize(of: url, quarterTurns: 0) {
            #expect(size.width > 0 && size.height > 0)
        }
        if let size = await ImageInfo.load(url).pixelSize {
            #expect(size.width > 0 && size.height > 0)
        }
    }

    // MARK: - 露出時間

    @Test("極端に小さい露出時間は表示しない（落ちない）",
          arguments: [1e-300, Double.leastNonzeroMagnitude, 1e-19])
    func tinyExposureIsEmpty(seconds: Double) {
        #expect(ExifRow.exposure(seconds) == "")
    }

    @Test("NaN と無限大の露出時間でも落ちない")
    func nonFiniteExposureDoesNotCrash() {
        #expect(ExifRow.exposure(.nan) == "")
        _ = ExifRow.exposure(.infinity)
    }
}
