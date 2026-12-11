import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// How thumbnails are made (from the small embedded image or from the full image)
@Suite("Thumbnail source")
struct ThumbnailSourceTests {
    private func source(of url: URL) throws -> CGImageSource {
        try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    @Test("HEIC thumbnails are made from the full image from the start")
    func heicUsesFullImage() throws {
        let folder = try TemporaryFolder()
        // On Macs that can't write HEIC, this can't be checked, so skip it
        guard let url = try? folder.writeImage("photo.heic", type: .heic) else { return }
        #expect(Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("JPEG, PNG, GIF and TIFF use the small embedded image",
          arguments: [("a.jpg", UTType.jpeg), ("b.png", .png), ("c.gif", .gif), ("d.tiff", .tiff)])
    func otherFormatsUseEmbeddedThumbnail(name: String, type: UTType) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, type: type)
        #expect(!Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("The format is decided by the content, not the extension (PNG content uses the embedded image even with .heic)")
    func decidesByContent() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("mislabeled.heic", type: .png)
        #expect(!Thumbnailer.makesThumbnailFromImage(try source(of: url)))
    }

    @Test("HEIC thumbnails are made smaller than the original (not falling back to loading the whole image)")
    func heicThumbnailIsSmall() async throws {
        let folder = try TemporaryFolder()
        guard let url = try? folder.writeImage("big.heic", width: 1200, height: 800, type: .heic) else { return }
        let thumbnail = try #require(await Thumbnailer.thumbnail(for: url, maxPixel: 200))
        let rep = try #require(thumbnail.representations.first)
        // ImageIO reads HEIF scaled down by an integer factor, so it may not be exactly the limit (200) but a bit larger
        // (400, 1/3, for this image). It's fine as long as it isn't the original size (1200)
        let longest = max(rep.pixelsWide, rep.pixelsHigh)
        #expect(longest < 1200)
        #expect(longest <= 200 * 2)
    }
}
