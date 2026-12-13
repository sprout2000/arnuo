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

    @Test("An embedded thumbnail is used only if it has the image's shape and is large enough for the strip")
    func checksEmbeddedThumbnailFits() {
        // A typical 160 × 120 thumbnail of a 4:3 photo is used as it is
        #expect(Thumbnailer.isUsableThumbnail(width: 160, height: 120, imageWidth: 4000, imageHeight: 3000, maxPixel: 200))
        // A 4:3 thumbnail (with black bars) of a 3:2 photo, or one left from before cropping, isn't
        #expect(!Thumbnailer.isUsableThumbnail(width: 160, height: 120, imageWidth: 6000, imageHeight: 4000, maxPixel: 200))
        // Too small to look sharp in the strip
        #expect(!Thumbnailer.isUsableThumbnail(width: 80, height: 60, imageWidth: 4000, imageHeight: 3000, maxPixel: 200))
        // A small image only needs its own size
        #expect(Thumbnailer.isUsableThumbnail(width: 40, height: 20, imageWidth: 40, imageHeight: 20, maxPixel: 200))
        // A very narrow image's thumbnail can't match its shape exactly in whole pixels
        #expect(Thumbnailer.isUsableThumbnail(width: 200, height: 3, imageWidth: 6000, imageHeight: 100, maxPixel: 200))
        // A portrait photo needs a portrait thumbnail
        #expect(!Thumbnailer.isUsableThumbnail(width: 160, height: 120, imageWidth: 3000, imageHeight: 4000, maxPixel: 200))
    }

    @Test("The image's size as shown swaps width and height for orientations that turn it a quarter turn")
    func orientedPixelSize() throws {
        let folder = try TemporaryFolder()
        let upright = try folder.writeImage("a.jpg", width: 60, height: 40, type: .jpeg, orientation: 1)
        let turned = try folder.writeImage("b.jpg", width: 60, height: 40, type: .jpeg, orientation: 6)
        let a = try #require(Thumbnailer.orientedPixelSize(of: try source(of: upright), at: 0))
        let b = try #require(Thumbnailer.orientedPixelSize(of: try source(of: turned), at: 0))
        #expect(a.width == 60 && a.height == 40)
        #expect(b.width == 40 && b.height == 60)
    }

    @Test("A JPEG thumbnail has the image's shape as shown, and is no larger than asked")
    func jpegThumbnailFitsImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.jpg", width: 900, height: 600, type: .jpeg, orientation: 6)
        let thumbnail = try #require(Thumbnailer.makeThumbnail(from: try source(of: url), index: 0, maxPixel: 200))
        #expect(thumbnail.height == 200)
        #expect(abs(thumbnail.width - 133) <= 1)
    }
}
