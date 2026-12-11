import CoreGraphics
import Foundation
import Testing
@testable import Arnuo

/// The app doesn't crash on extreme values from broken files where decimals become integers
@Suite("Safe conversion")
struct SafeConversionTests {
    // MARK: - Sizes

    @Test("Normal sizes become rounded integers")
    func normalSizeIsRounded() throws {
        let size = try #require(CGSize(width: 99.6, height: 20.2).integerPixelSize)
        #expect(size.width == 100)
        #expect(size.height == 20)
    }

    @Test("Infinity, NaN, values that don't fit in Int, and 0 or below give nil (no crash)",
          arguments: [CGSize(width: CGFloat.infinity, height: 10), CGSize(width: 10, height: CGFloat.nan),
                      CGSize(width: 1e40, height: 1e40), CGSize(width: -CGFloat.infinity, height: 10),
                      CGSize(width: 0, height: 10), CGSize(width: 10, height: -5)])
    func invalidSizeIsNil(size: CGSize) {
        #expect(size.integerPixelSize == nil)
    }

    @Test("An SVG with an extreme size doesn't crash when its size is checked")
    func hugeSVGDoesNotCrash() async throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="1e40" height="1e40"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("huge.svg", svg)
        // How macOS reads the size isn't known, so only check that it doesn't crash and the values are positive
        if let size = ViewerModel.exportSize(of: url, quarterTurns: 0) {
            #expect(size.width > 0 && size.height > 0)
        }
        if let size = await ImageInfo.load(url).pixelSize {
            #expect(size.width > 0 && size.height > 0)
        }
    }

    // MARK: - Exposure times

    @Test("Extremely small exposure times aren't shown (no crash)",
          arguments: [1e-300, Double.leastNonzeroMagnitude, 1e-19])
    func tinyExposureIsEmpty(seconds: Double) {
        #expect(ExifRow.exposure(seconds) == "")
    }

    @Test("NaN and infinite exposure times don't crash")
    func nonFiniteExposureDoesNotCrash() {
        #expect(ExifRow.exposure(.nan) == "")
        _ = ExifRow.exposure(.infinity)
    }
}
