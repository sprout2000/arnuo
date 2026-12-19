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

    @Test("A still GIF is read scaled down with ImageIO like a photo (not at full size with NSImage)")
    func stillGIFIsScaledDown() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("big.gif", width: 3000, height: 1000, type: .gif)
        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 2048))
        // Decoded here (in the background), at the limit, with its full size kept for zooming
        let loaded = try #require(decoded.cgImage)
        #expect(loaded.width == 2048)
        #expect(decoded.isReduced && decoded.size == CGSize(width: 3000, height: 1000))
        #expect(!decoded.isAnimated)
        let image = try #require(decoded.processingImage(maxPixel: 2048))
        #expect(image.width == 2048)
        #expect(abs(image.height - 683) <= 1)
    }

    // MARK: - Primary image

    /// A HEIC file whose primary image (30 × 60 unless given) is stored after another image (40 × 20)
    private func writeHEICWithLaterPrimary(in folder: TemporaryFolder,
                                           width: Int = 30, height: Int = 60) throws -> URL {
        let url = folder.file("primary.heic")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.heic.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20), nil)
        CGImageDestinationAddImage(destination, try TestImage.make(width: width, height: height),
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

    @Test("A later primary image scaled down has opaque edges and whole pixels, in the canvas and in thumbnails")
    func laterPrimaryScaledDown() throws {
        let folder = try TemporaryFolder()
        // 250 / 601 doesn't scale 301 to a whole number of pixels
        let url = try writeHEICWithLaterPrimary(in: folder, width: 301, height: 601)

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 250))
        let image = try #require(decoded.processingImage)
        #expect(image.height == 250)
        #expect(image.width == 125)
        for (x, y) in [(0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)] {
            #expect(try alpha(of: image, x: x, y: y) == 255)
        }

        // The thumbnail strip's thumbnail isn't capped at the first image's size (40 pixels)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let thumbnail = try #require(Thumbnailer.makeThumbnail(
            from: source, index: Thumbnailer.largestImageIndex(of: source, url: url), maxPixel: 100))
        #expect(thumbnail.height == 100)
        #expect(abs(thumbnail.width - 50) <= 1)
    }

    /// The alpha of one pixel (x from the left, y from the top)
    private func alpha(of image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return data[(y * image.width + x) * 4 + 3]
    }
}
