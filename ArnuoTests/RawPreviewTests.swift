import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Showing the RAW preview image first.
/// Tests can't create RAW files, so this checks that non-RAW files don't use the preview
@Suite("RAW preview")
struct RawPreviewTests {
    @Test("Non-RAW images don't use the preview", arguments: [
        ("a.png", UTType.png), ("b.jpg", UTType.jpeg), ("c.tif", UTType.tiff)
    ])
    func nonRawImageHasNoPreview(name: String, type: UTType) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 2000, height: 1000, type: type)
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
    }

    @Test("Even with a RAW extension, a file whose content isn't RAW doesn't use the preview")
    func mislabeledRawHasNoPreview() throws {
        let folder = try TemporaryFolder()
        // The content is PNG, but the extension is .dng
        let url = try folder.writeImage("photo.dng", width: 2000, height: 1000, type: .png)
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
        // Normal loading shows it as PNG, as its content is
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 2000, height: 1000))
    }

    @Test("Unreadable files don't use the preview")
    func unreadableFileHasNoPreview() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("broken.cr2", "dummy")
        #expect(CanvasView.decodeRawPreview(at: url, maxPixel: 4000) == nil)
    }
}
