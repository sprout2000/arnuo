import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Copy Image, Recognize Text, Set as Desktop Picture and Auto Enhance
@Suite("Image actions")
struct ImageActionTests {
    private func size(of data: Data) throws -> (width: Int, height: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try #require(props[kCGImagePropertyPixelWidth] as? Int),
                try #require(props[kCGImagePropertyPixelHeight] as? Int))
    }

    private func size(of url: URL) throws -> (width: Int, height: Int) {
        try size(of: try Data(contentsOf: url))
    }

    // MARK: - Copy Image

    @Test("The copied data is both PNG and TIFF, in the on-screen orientation")
    func pasteboardData() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let data = try #require(ViewerModel.pasteboardData(for: url, quarterTurns: 1))
        let png = try size(of: data.png)
        let tiff = try size(of: data.tiff)
        #expect(png.width == 20 && png.height == 40)
        #expect(tiff.width == 20 && tiff.height == 40)
    }

    @Test("An unreadable file isn't copied")
    func pasteboardDataForUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("broken.png", "dummy")
        #expect(ViewerModel.pasteboardData(for: url, quarterTurns: 0) == nil)
    }

    // MARK: - Set as Desktop Picture

    @Test("The desktop picture copy's name stays within 255 bytes, shortening a long image name")
    func desktopPictureNameFitsLimit() {
        #expect(ViewerModel.desktopPictureName(base: "photo", tag: "ABCD1234", fileExtension: "heic")
                == "photo-ABCD1234.heic")
        // 100 Japanese characters with a voiced mark (9 bytes each when decomposed)
        let long = String(repeating: "が", count: 100)
        let name = ViewerModel.desktopPictureName(base: long, tag: "ABCD1234", fileExtension: "heic")
        #expect(name.decomposedStringWithCanonicalMapping.utf8.count <= 255)
        #expect(name.hasPrefix("がが") && name.hasSuffix("-ABCD1234.heic"))
    }

    @Test("Unrotated JPEG and PNG also use a copy, not the original (so moving the photo doesn't remove the desktop picture)")
    func desktopPictureCopiesOriginal() throws {
        let folder = try TemporaryFolder()
        let jpeg = try folder.writeImage("a.jpg", type: .jpeg)
        let output = folder.url.appendingPathComponent("out", isDirectory: true)
        let file = try #require(ViewerModel.desktopPictureFile(for: jpeg, quarterTurns: 0, folder: output))
        #expect(file != jpeg)
        #expect(file.deletingLastPathComponent().standardizedFileURL == output.standardizedFileURL)
        #expect(file.pathExtension == "jpg")
        // The content is the same as the original file
        #expect(try Data(contentsOf: file) == Data(contentsOf: jpeg))
        // The desktop picture file remains even if the original photo is deleted
        try FileManager.default.removeItem(at: jpeg)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("When rotated, or in a format macOS can't use as is, a HEIC with the orientation applied is made")
    func desktopPictureMakesHEIC() throws {
        let folder = try TemporaryFolder()
        let png = try folder.writeImage("a.png", width: 40, height: 20)
        let gif = try folder.writeImage("b.gif", width: 40, height: 20, type: .gif)
        let output = folder.url.appendingPathComponent("out", isDirectory: true)

        let rotated = try #require(ViewerModel.desktopPictureFile(for: png, quarterTurns: 1, folder: output))
        #expect(rotated.pathExtension == "heic")
        let rotatedSize = try size(of: rotated)
        #expect(rotatedSize.width == 20 && rotatedSize.height == 40)

        let converted = try #require(ViewerModel.desktopPictureFile(for: gif, quarterTurns: 0, folder: output))
        #expect(converted.pathExtension == "heic")
    }

    @Test("Earlier desktop picture copies are kept up to a fixed number, newest first (another desktop may be using them)")
    func desktopPictureKeepsRecentCopies() throws {
        let folder = try TemporaryFolder()
        let png = try folder.writeImage("a.png")
        let output = folder.url.appendingPathComponent("out", isDirectory: true)
        var made: [URL] = []
        for _ in 0..<5 {
            made.append(try #require(ViewerModel.desktopPictureFile(for: png, quarterTurns: 0, folder: output,
                                                                    keepCount: 3)))
            // Age is told by creation time, so wait a little in between
            Thread.sleep(forTimeInterval: 0.05)
        }
        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: output.path))
        #expect(remaining == Set(made.suffix(3).map(\.lastPathComponent)))
    }

    // MARK: - Recognize Text

    @Test("Recognizes the text in an image")
    func recognizesText() throws {
        let width = 800, height = 200
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let text = NSAttributedString(string: "HELLO WORLD", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 80),
            .foregroundColor: NSColor.black
        ])
        text.draw(at: NSPoint(x: 40, y: 50))
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(context.makeImage())

        let lines = TextRecognizer.recognize(in: image)
        let joined = lines.joined(separator: " ").uppercased()
        #expect(joined.contains("HELLO"))
        #expect(joined.contains("WORLD"))
    }

    @Test("Recognizes nothing in an image without text")
    func noTextInPlainImage() throws {
        let image = try TestImage.make(width: 200, height: 100)
        #expect(TextRecognizer.recognize(in: image).isEmpty)
    }

    // MARK: - Auto Enhance

    @Test("Auto Enhance doesn't change the size")
    func autoEnhanceKeepsSize() throws {
        var settings = EditSettings()
        settings.autoEnhance = true
        let result = try #require(EditRenderer.render(try TestImage.make(width: 40, height: 20), settings))
        #expect(result.width == 40 && result.height == 20)
    }
}
