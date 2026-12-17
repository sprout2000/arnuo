import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Strings for the bottom toolbar and the Exif information
@Suite("Formatting")
struct FormattingTests {
    // MARK: - Format names

    @Test("The format name comes from the file's content (correct even if the extension doesn't match)")
    func formatNameFollowsContent() throws {
        let folder = try TemporaryFolder()
        // The content is PNG, but the extension is .jpg
        let url = try folder.writeImage("mislabeled.jpg", type: .png)
        #expect(ImageInfo.formatName(of: url) == "PNG")
    }

    @Test("JPEG and TIFF get the same name however the extension is written")
    func formatNameNormalizesJPEGAndTIFF() throws {
        let folder = try TemporaryFolder()
        #expect(ImageInfo.formatName(of: try folder.writeImage("a.jpg", type: .jpeg)) == "JPEG")
        #expect(ImageInfo.formatName(of: try folder.writeImage("b.tif", type: .tiff)) == "TIFF")
    }

    @Test("SVG, which ImageIO can't handle, is named from the extension")
    func formatNameForSVGUsesExtension() throws {
        let folder = try TemporaryFolder()
        #expect(ImageInfo.formatName(of: try folder.writeText("icon.svg", minimalSVG)) == "SVG")
    }

    @Test("JPEG XL extensions are shown as JPEG XL")
    func formatNameForJPEGXL() throws {
        let folder = try TemporaryFolder()
        // Even for a file whose content can't be read, the name comes from the extension
        #expect(ImageInfo.formatName(of: try folder.writeText("photo.jxl", "dummy")) == "JPEG XL")
    }

    @Test("JPEG XL is among the types the Open dialog accepts")
    func jpegXLIsSelectable() {
        let identifiers = ViewerModel.supportedTypes.map(\.identifier)
        #expect(identifiers.contains("public.jpeg-xl"))
    }

    // MARK: - Exif values

    @Test("Exposure times under 1 second are shown as fractions",
          arguments: [(1.0 / 250, "1/250 s"), (1.0 / 60, "1/60 s"), (0.5, "1/2 s")])
    func shortExposureIsFraction(seconds: Double, expected: String) {
        #expect(ExifRow.exposure(seconds) == expected)
    }

    @Test("Exposure times under 1 second that aren't close to 1/n are shown as decimals", arguments: [0.8, 0.6, 0.3])
    func shortExposureIsDecimal(seconds: Double) {
        #expect(ExifRow.exposure(seconds) == ExifRow.number(seconds, digits: 1) + " s")
    }

    @Test("An exposure time of 1/3 second is shown as a fraction")
    func thirdOfASecondIsFraction() {
        #expect(ExifRow.exposure(1.0 / 3) == "1/3 s")
    }

    @Test("Exposure times of 1 second or more are shown in seconds")
    func longExposureIsSeconds() {
        #expect(ExifRow.exposure(2) == ExifRow.number(2, digits: 1) + " s")
    }

    @Test("F-numbers and focal lengths a lens can't have (0, or a placeholder such as 2147483647) aren't shown",
          arguments: [0.0, -1, 2_147_483_647])
    func impossibleLensValuesAreHidden(value: Double) {
        #expect(ExifRow.fNumber(value).isEmpty)
        #expect(ExifRow.focalLength(value).isEmpty)
    }

    @Test("F-numbers below 1 keep two decimals (f/0.95 isn't rounded to f/1), others one")
    func fNumberDecimals() {
        // The decimal separator depends on the system language, so check the number of characters
        #expect(ExifRow.fNumber(0.95).count == 6)   // e.g. "f/0.95"
        #expect(ExifRow.fNumber(2.8).count == 5)    // e.g. "f/2.8"
        #expect(ExifRow.fNumber(16) == "f/16")
        #expect(ExifRow.focalLength(50) == "50 mm")
    }

    @Test("Numbers omit unnecessary trailing zeros")
    func numberDropsTrailingZeros() {
        // The decimal separator depends on the system language, so check the number of characters
        #expect(ExifRow.number(2.0, digits: 1) == "2")
        #expect(ExifRow.number(2.8, digits: 1).count == 3)          // e.g. "2.8"
        #expect(ExifRow.number(2.85, digits: 1).count == 3)         // Up to one decimal place
    }

    @Test("Date Taken shows the time as written, also in the hour skipped when daylight saving time starts")
    func dateTakenKeepsWrittenTime() throws {
        // 02:30 on 10 March 2024 doesn't exist in New York; it's read and shown in UTC, whatever the system's zone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 2, minute: 30)))
        var style = Date.FormatStyle(date: .long, time: .standard)
        style.timeZone = .gmt
        #expect(ExifRow.dateTaken("2024:03:10 02:30:00") == date.formatted(style))
        // Not a date: shown as written
        #expect(ExifRow.dateTaken("unknown") == "unknown")
    }
}
