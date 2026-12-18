import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Image loading, thumbnails and ICO
@Suite("Image decoding")
struct ImageDecodingTests {
    @Test("A normal image is loaded at its original size")
    func decodesAtFullSize() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(!decoded.isReduced)
    }

    @Test("A photo rotated 90° by EXIF has its width and height swapped as displayed", arguments: [5, 6, 7, 8])
    func swapsSizeForRotatedOrientation(orientation: Int) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("rotated.jpg", width: 40, height: 20,
                                        type: .jpeg, orientation: orientation)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 20, height: 40))
    }

    @Test("With an EXIF orientation that doesn't rotate, width and height stay as they are", arguments: [1, 2, 3, 4])
    func keepsSizeForUnrotatedOrientation(orientation: Int) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("upright.jpg", width: 40, height: 20,
                                        type: .jpeg, orientation: orientation)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
    }

    @Test("An image larger than the limit is loaded scaled down, keeping the actual size as the original")
    func reducesLargeImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("large.png", width: 400, height: 200)

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 100))
        #expect(decoded.isReduced)
        #expect(decoded.size == CGSize(width: 400, height: 200))   // Scales are calculated with the original size
        #expect(decoded.loadedPixelLength == 100)
    }

    @Test("An image smaller than the limit isn't scaled down")
    func doesNotReduceSmallImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("small.png", width: 40, height: 20)

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 100))
        #expect(!decoded.isReduced)
    }

    @Test("An unreadable file gives nil")
    func undecodableFileReturnsNil() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        #expect(CanvasView.decodeImage(at: url) == nil)
    }

    // MARK: - ICO

    @Test("For ICO, the largest image inside is chosen")
    func picksLargestIconImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))

        let index = Thumbnailer.largestImageIndex(of: source, url: url)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 64)
    }

    @Test("Formats other than ICO and ICNS use the first image (index 0)")
    func otherFormatsUseFirstImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(Thumbnailer.largestImageIndex(of: source, url: url) == 0)
    }

    // MARK: - Thumbnails

    @Test("Thumbnails are made with the long side within the limit")
    func thumbnailIsSmall() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("photo.png", width: 1000, height: 500)

        let thumbnail = try #require(await Thumbnailer.thumbnail(for: url))
        #expect(max(thumbnail.size.width, thumbnail.size.height) <= Thumbnailer.defaultMaxPixel)
    }

    @Test("Images read with NSImage (such as GIF) are made at most the asked size for processing (the editor's preview)")
    func processingImageIsLimited() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("big.gif", width: 3000, height: 1000, type: .gif)
        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 2048))
        let image = try #require(decoded.processingImage(maxPixel: 2048))
        #expect(image.width == 2048)
        #expect(abs(image.height - 683) <= 1)
    }

    // MARK: - Primary image

    /// A HEIC file whose primary image (30 × 60) is stored after another image (40 × 20)
    private func writeHEICWithLaterPrimary(in folder: TemporaryFolder) throws -> URL {
        let url = folder.file("primary.heic")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20), nil)
        CGImageDestinationAddImage(destination, try TestImage.make(width: 30, height: 60),
                                   [kCGImagePropertyPrimaryImage: 1] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        try #require(CGImageSourceGetPrimaryImageIndex(source) == 1)
        return url
    }

    @Test("A HEIF file's primary image is shown and measured, also when another image comes first")
    func primaryImageIsRead() throws {
        let folder = try TemporaryFolder()
        let url = try writeHEICWithLaterPrimary(in: folder)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 30, height: 60))
        // Scaled down, it's still the primary image (ImageIO's own thumbnail would be capped at the first image's size)
        let reduced = try #require(CanvasView.decodeImage(at: url, maxPixel: 50))
        #expect(reduced.isReduced)
        #expect(reduced.size == CGSize(width: 30, height: 60))
        #expect(reduced.loadedPixelLength == 50)
        let size = try #require(ImageSize.propertiesSize(of: url))
        #expect(size.width == 30 && size.height == 60)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(Thumbnailer.largestImageIndex(of: source, url: url) == 1)
    }
}
