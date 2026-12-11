import Foundation
import CoreGraphics
import Testing
@testable import Arnuo

/// Finding the actual size the same way for the information display, saving, resizing and display
@Suite("Image size")
@MainActor
struct ImageSizeTests {
    @Test("A normal image returns its width and height as they are")
    func plainImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 40)
        #expect(size.height == 20)
    }

    @Test("Width and height are swapped only when the EXIF orientation is a 90° rotation (5 to 8)")
    func orientedSize() {
        for orientation in 1...8 {
            let size = ImageSize.oriented(width: 40, height: 30, orientation: orientation)
            let swapped = orientation >= 5
            #expect(size.width == (swapped ? 30 : 40))
            #expect(size.height == (swapped ? 40 : 30))
        }
    }

    @Test("For ICO, the size of the largest image, not the first")
    func iconUsesLargestImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 64)
        #expect(size.height == 64)
    }

    @Test("For ICO, the information field, resizing and display sizes agree")
    func iconSizesAgree() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("app.ico", sizes: [16, 64, 32])
        let info = try #require(await ImageInfo.load(url).pixelSize)
        let export = try #require(ViewerModel.exportSize(of: url, quarterTurns: 0))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(info.width == export.width && info.height == export.height)
        #expect(Int(decoded.size.width) == export.width && Int(decoded.size.height) == export.height)
    }

    @Test("For SVG, the size is found with NSImage instead of ImageIO")
    func svgUsesNSImage() throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("a.svg", svg)
        #expect(ImageSize.propertiesSize(of: url) == nil)
        let size = try #require(ImageSize.pixelSize(of: url))
        #expect(size.width == 120)
        #expect(size.height == 80)
    }

    @Test("The information field reads the format and size from a file opened once (PNG)")
    func infoReadsFormatAndSizeTogether() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 30, height: 10)
        let info = await ImageInfo.load(url)
        #expect(info.format == "PNG")
        let size = try #require(info.pixelSize)
        #expect(size.width == 30 && size.height == 10)
    }

    @Test("Even SVG, which ImageIO can't read, shows a format and size in the information field")
    func infoForSVG() async throws {
        let folder = try TemporaryFolder()
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect width="10" height="10"/></svg>"#
        let url = try folder.writeText("a.svg", svg)
        let info = await ImageInfo.load(url)
        #expect(info.format == "SVG")
        let size = try #require(info.pixelSize)
        #expect(size.width == 120 && size.height == 80)
    }

    @Test("An unreadable file gives nil")
    func unreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "not an image")
        #expect(ImageSize.pixelSize(of: url) == nil)
    }
}

/// How bitmaps to draw into are made (shared by rotating, compositing over white, scaling down and editing)
@Suite("Bitmap context")
struct BitmapContextTests {
    @Test("An RGB image is drawn in its own color space")
    func keepsRGBColorSpace() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        #expect(image.drawingColorSpace.name == CGColorSpace.displayP3)
    }

    @Test("A gray image is drawn in sRGB")
    func grayUsesSRGB() throws {
        let gray = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try #require(context.makeImage())
        #expect(image.drawingColorSpace.name == CGColorSpace.sRGB)
    }

    @Test("Made with the given size and transparency handling")
    func makesContextWithSizeAndAlpha() throws {
        let image = try TestImage.make(width: 10, height: 5)
        let context = try #require(image.makeBitmapContext(width: 30, height: 20, alpha: .noneSkipLast))
        #expect(context.width == 30 && context.height == 20)
        #expect(context.alphaInfo == .noneSkipLast)
    }
}
