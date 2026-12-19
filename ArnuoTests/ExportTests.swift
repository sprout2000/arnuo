import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Save As and Resize Image
@Suite("Export")
struct ExportTests {
    /// The size, type and EXIF orientation of a written image
    private func info(of url: URL) throws -> (width: Int, height: Int, type: String, orientation: Int) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try #require(props[kCGImagePropertyPixelWidth] as? Int)
        let height = try #require(props[kCGImagePropertyPixelHeight] as? Int)
        let type = try #require(CGImageSourceGetType(source) as String?)
        return (width, height, type, props[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    // MARK: - Writing

    /// Writes a 16-bit-per-channel PNG
    private func write16BitPNG(_ name: String, in folder: TemporaryFolder, width: Int, height: Int) throws -> URL {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0,
                                             space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let url = folder.file(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func depth(of url: URL) throws -> Int {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return try #require(props[kCGImagePropertyDepth] as? Int)
    }

    @Test("A 16-bit image stays 16-bit when saved as PNG or TIFF, rotated or edited")
    func keepsDeepColor() throws {
        let folder = try TemporaryFolder()
        let source = try write16BitPNG("deep.png", in: folder, width: 40, height: 20)
        let sourceDepth = try depth(of: source)
        try #require(sourceDepth == 16)

        let rotated = folder.file("rotated.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 1, maxPixel: nil, to: rotated, format: .png))
        #expect(try depth(of: rotated) == 16)
        #expect(try info(of: rotated).width == 20)

        let tiff = folder.file("copy.tiff")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: tiff, format: .tiff))
        #expect(try depth(of: tiff) == 16)

        var settings = EditSettings()
        settings.exposure = 10
        let edited = folder.file("edited.png")
        #expect(EditRenderer.export(from: source, settings: settings, to: edited, format: .png))
        #expect(try depth(of: edited) == 16)
    }

    @Test("Resize Image at the original size keeps a 16-bit image 16-bit, as Save As does (also rotated, or from a TIFF)")
    func resizeAtOriginalSizeKeepsDeepColor() throws {
        let folder = try TemporaryFolder()
        let source = try write16BitPNG("deep.png", in: folder, width: 40, height: 20)
        try #require(try depth(of: source) == 16)

        let same = folder.file("same.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 40, size: (40, 20), to: same, format: .png))
        #expect(try depth(of: same) == 16)
        #expect(try info(of: same).width == 40)
        // From a 16-bit TIFF, and rotated
        let tiff = folder.file("deep.tiff")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: tiff, format: .tiff))
        try #require(try depth(of: tiff) == 16)
        for (turns, format, name) in [(0, ExportFormat.tiff, "same.tiff"), (1, .png, "turned.png"), (1, .tiff, "turned.tiff")] {
            let output = folder.file(name)
            let size = turns == 0 ? (40, 20) : (20, 40)
            #expect(ViewerModel.exportImage(from: tiff, quarterTurns: turns, maxPixel: 40, size: size, to: output, format: format))
            #expect(try depth(of: output) == 16, "\(name)")
        }
        // From a 16-bit TIFF turned by its EXIF orientation (shown 20 × 40)
        let oriented = folder.file("oriented.tiff")
        let tiffSource = try #require(CGImageSourceCreateWithURL(tiff as CFURL, nil))
        let destination = try #require(CGImageDestinationCreateWithURL(oriented as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(destination, tiffSource, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let fromOriented = folder.file("from-oriented.png")
        #expect(ViewerModel.exportImage(from: oriented, quarterTurns: 0, maxPixel: 40, size: (20, 40), to: fromOriented, format: .png))
        #expect(try depth(of: fromOriented) == 16)
    }

    @Test("Can save in another format (PNG → JPEG)")
    func convertsFormat() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 40, height: 20)
        let destination = folder.file("a.jpg")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .jpeg))
        let result = try info(of: destination)
        #expect(result.width == 40 && result.height == 20)
        #expect(result.type == UTType.jpeg.identifier)
    }

    @Test("Resizing makes the long side the given size and keeps the aspect ratio")
    func resizesToLongestSide() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("large.png", width: 400, height: 200)
        let destination = folder.file("small.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 100, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 100 && result.height == 50)
    }

    @Test("Resize Image saves at exactly the size shown, also when ImageIO would round the short side down")
    func resizesToExactSize() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("odd.png", width: 1001, height: 667)
        let destination = folder.file("small.png")
        // 151 × 100.6…: the panel shows 101, ImageIO's scaled-down loading gives 100
        let height = ViewerModel.resizedHeight(forWidth: 151, original: (1001, 667))
        #expect(height == 101)
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 151, size: (151, height),
                                        to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 151 && result.height == 101)
    }

    @Test("Making up the rounding pixel keeps an opaque image without alpha, and a grayscale one gray")
    func exactSizeKeepsPixelFormat() throws {
        let folder = try TemporaryFolder()
        // Opaque color
        let opaque = try folder.writeImage("opaque.jpg", width: 1001, height: 667, type: .jpeg)
        let opaqueOut = folder.file("opaque.png")
        #expect(ViewerModel.exportImage(from: opaque, quarterTurns: 0, maxPixel: 151, size: (151, 101),
                                        to: opaqueOut, format: .png))
        let opaqueProps = try properties(of: opaqueOut)
        #expect(opaqueProps[kCGImagePropertyPixelHeight] as? Int == 101)
        #expect(opaqueProps[kCGImagePropertyHasAlpha] as? Bool != true)
        // Grayscale
        let grayURL = folder.file("gray.png")
        let gray = try #require(CGContext(data: nil, width: 1001, height: 667, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(grayURL as CFURL,
                                                                        UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, gray, nil)
        #expect(CGImageDestinationFinalize(destination))
        let grayOut = folder.file("gray-small.png")
        #expect(ViewerModel.exportImage(from: grayURL, quarterTurns: 0, maxPixel: 151, size: (151, 101),
                                        to: grayOut, format: .png))
        let grayProps = try properties(of: grayOut)
        #expect(grayProps[kCGImagePropertyPixelHeight] as? Int == 101)
        #expect(grayProps[kCGImagePropertyColorModel] as? String == (kCGImagePropertyColorModelGray as String))
        #expect(grayProps[kCGImagePropertyHasAlpha] as? Bool != true)
    }

    @Test("Scaling down for the editor, thumbnails and Copy Image still gives RGBA, also for an opaque grayscale image")
    func scaledStaysRGBA() throws {
        let gray = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage())
        let small = try #require(ViewerModel.scaled(gray, maxPixel: 100))
        #expect(small.width == 100 && small.height == 50)
        #expect(small.colorSpace?.model == .rgb)
        #expect(small.alphaInfo == .premultipliedLast)
    }

    private func properties(of url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test("An exact size that differs by more than rounding isn't forced (the image isn't squashed or enlarged)")
    func exactSizeOnlyMakesUpRounding() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("wide.png", width: 400, height: 200)
        // Turned the other way (e.g. the rotation was reset while the panel was open): saved as decoded
        let turned = folder.file("turned.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 200, size: (100, 200),
                                        to: turned, format: .png))
        let turnedInfo = try info(of: turned)
        #expect(turnedInfo.width == 200 && turnedInfo.height == 100)
        // Larger than the decoded image: not enlarged
        let larger = folder.file("larger.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 800, size: (800, 400),
                                        to: larger, format: .png))
        let largerInfo = try info(of: larger)
        #expect(largerInfo.width == 400 && largerInfo.height == 200)
    }

    @Test("SVG is scaled down and then rotated when saved (a format ImageIO can't read)")
    func resizesAndRotatesSVG() throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let source = try folder.writeText("a.svg", svg)
        let destination = folder.file("a.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 1, maxPixel: 60, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 40 && result.height == 60)
    }

    @Test("An SVG with a huge declared size is drawn at the size limit directly, not in full first")
    func decodesHugeSVGAtLimit() throws {
        let folder = try TemporaryFolder()
        // Drawing this in full would need a 100000×100000 bitmap, which can't be made
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="100000" height="50000"><rect width="10" height="10"/></svg>"#
        let source = try folder.writeText("huge.svg", svg)
        let image = try #require(ViewerModel.decodedImage(at: source, quarterTurns: 1, maxPixel: 1000))
        #expect(image.width == 500 && image.height == 1000)
    }

    @Test("An icon is taken at its largest image and then scaled down with high quality", arguments: [48, 20, 10])
    func scalesIconFromLargestImage(maxPixel: Int) throws {
        let folder = try TemporaryFolder()
        // The smaller image has another color: built from it, the result would be red rather than blue
        let small = try TestImage.make(width: 32, height: 32) { _, _ in (1, 0, 0) }
        let large = try TestImage.make(width: 64, height: 64) { x, y in (x + y).isMultiple(of: 2) ? (0, 0, 1) : (0, 0.5, 1) }
        let source = try folder.writeImages("a.ico", [small, large], type: .ico)
        let full = try #require(CanvasView.decodeImage(at: source, maxPixel: nil)?.processingImage)
        // An icon's largest image, whatever the screen's scale (asked for a small size, NSImage hands back the smaller one)
        #expect(full.width == 64)
        let expected = try #require(ViewerModel.scaled(full, maxPixel: maxPixel))
        let image = try #require(ViewerModel.decodedImage(at: source, quarterTurns: 0, maxPixel: maxPixel))
        #expect(image.width == expected.width && image.height == expected.height)
        #expect(image.dataProvider?.data as Data? == expected.dataProvider?.data as Data?)
    }

    @Test("An SVG is drawn at exactly its size or the limit, not at the screen's scale")
    func drawsSVGAtExactPixelSize() throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let decoded = try #require(CanvasView.decodeImage(at: try folder.writeText("a.svg", svg), maxPixel: nil))
        let full = try #require(decoded.processingImage)
        #expect(full.width == 120 && full.height == 80)
        let limited = try #require(decoded.processingImage(maxPixel: 60))
        #expect(limited.width == 60 && limited.height == 40)
    }

    @Test("ICO is saved at the size of its largest image (the same as the Resize Image panel)")
    func exportsLargestIconImage() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let destination = folder.file("app.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .png))
        let result = try info(of: destination)
        let expected = try #require(ViewerModel.exportSize(of: source, quarterTurns: 0))
        #expect(result.width == expected.width && result.height == expected.height)
        #expect(result.width == 64)
    }

    @Test("An image rotated on screen is saved in that orientation")
    func appliesViewRotation() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 40, height: 20)
        let destination = folder.file("rotated.png")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 1, maxPixel: nil, to: destination, format: .png))
        let result = try info(of: destination)
        #expect(result.width == 20 && result.height == 40)
    }

    @Test("A photo rotated by EXIF is saved in its displayed orientation, with the orientation set to normal")
    func appliesExifOrientation() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let destination = folder.file("upright.jpg")
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .jpeg))
        let result = try info(of: destination)
        #expect(result.width == 20 && result.height == 40)
        #expect(result.orientation == 1)
    }

    @Test("Can save over the original file")
    func overwritesSourceFile() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 400, height: 200)
        #expect(ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: 100, to: source, format: .png))
        let result = try info(of: source)
        #expect(result.width == 100 && result.height == 50)
        // No temporary file used for writing is left behind
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(names == ["a.png"])
    }

    @Test("An unreadable file can't be saved")
    func failsForUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeText("broken.png", "dummy")
        let destination = folder.file("out.png")
        #expect(!ViewerModel.exportImage(from: source, quarterTurns: 0, maxPixel: nil, to: destination, format: .png))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    // MARK: - Formats and names

    @Test("Chooses the format matching the original (PNG for formats that can't be written as is)")
    func matchingFormat() throws {
        let folder = try TemporaryFolder()
        #expect(ExportFormat.matching(try folder.writeImage("a.png", type: .png)) == .png)
        #expect(ExportFormat.matching(try folder.writeImage("b.jpg", type: .jpeg)) == .jpeg)
        #expect(ExportFormat.matching(try folder.writeImage("c.tif", type: .tiff)) == .tiff)
        #expect(ExportFormat.matching(try folder.writeImage("d.gif", type: .gif)) == .png)
        #expect(ExportFormat.matching(try folder.writeImage("e.bmp", type: .bmp)) == .png)
    }

    @Test("The name suggested in the save dialog. Resizing appends the size")
    func exportFileName() {
        let url = URL(fileURLWithPath: "/tmp/photo.png")
        #expect(ViewerModel.exportFileName(for: url, format: .jpeg, size: nil) == "photo.jpg")
        #expect(ViewerModel.exportFileName(for: url, format: .png, size: (1280, 853)) == "photo-1280x853.png")
    }

    // MARK: - Resize calculations

    @Test("Setting the width or height sets the other, keeping the aspect ratio")
    func keepsAspectRatio() {
        let original = (width: 1920, height: 1280)
        #expect(ViewerModel.resizedHeight(forWidth: 960, original: original) == 640)
        #expect(ViewerModel.resizedWidth(forHeight: 320, original: original) == 480)
        // Even when made too small, at least 1 pixel remains
        #expect(ViewerModel.resizedHeight(forWidth: 1, original: original) == 1)
    }

    @Test("The original size for resizing reflects the EXIF orientation and the on-screen rotation")
    func exportSizeReflectsOrientation() throws {
        let folder = try TemporaryFolder()
        let photo = try folder.writeImage("photo.jpg", width: 40, height: 20, type: .jpeg, orientation: 6)
        let size = try #require(ViewerModel.exportSize(of: photo, quarterTurns: 0))
        #expect(size.width == 20 && size.height == 40)
        let rotated = try #require(ViewerModel.exportSize(of: photo, quarterTurns: 1))
        #expect(rotated.width == 40 && rotated.height == 20)
    }

    // MARK: - Format in the save dialog

    @Test("Changing Format replaces an image extension, and keeps a dot the user typed in the name",
          arguments: [
            ("photo.jpg", "photo.png"),
            ("photo.TIF", "photo.png"),
            ("photo.png", "photo.png"),
            ("Trip.2024", "Trip.2024.png"),
            ("v1.final", "v1.final.png"),
            ("photo", "photo.png")
          ])
    func formatChangeRenames(name: String, expected: String) {
        #expect(ExportFormat.png.fileName(from: name) == expected)
    }
}
