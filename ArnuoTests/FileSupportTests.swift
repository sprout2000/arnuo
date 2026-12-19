import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Deciding which files can be opened (supported formats, hidden files, content checks)
@MainActor
@Suite("File support")
struct FileSupportTests {
    let model = ViewerModel()

    // MARK: - Supported formats

    @Test("Files with a supported extension can be opened (case-insensitive)",
          arguments: ["a.png", "b.JPG", "c.jpeg", "d.HeIc", "e.avif", "f.webp", "g.tif", "h.icns", "i.jxl", "j.JXL",
                     "k.jp2", "l.psd", "m.TGA", "n.dng", "o.CR3", "p.nef", "q.arw", "r.raf",
                     "s.jfif", "t.JPE", "u.apng", "v.heics", "w.avifs", "x.HIF", "y.dib", "z.j2c"])
    func supportedExtensions(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText(name, "dummy")
        #expect(model.isSupported(url))
    }

    @Test("Unsupported extensions can't be opened", arguments: ["a.txt", "b.xcf", "c.pdf", "d.svgz", "noextension"])
    func unsupportedExtensions(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText(name, "dummy")
        #expect(!model.isSupported(url))
    }

    @Test("Folders can't be opened even with an image extension")
    func folderIsNotSupported() throws {
        let folder = try TemporaryFolder()
        let url = try folder.makeFolder("photos.png")
        #expect(!model.isSupported(url))
    }

    @Test("Files that don't exist can't be opened")
    func missingFileIsNotSupported() throws {
        let folder = try TemporaryFolder()
        #expect(!model.isSupported(folder.file("missing.png")))
    }

    // MARK: - Hidden files

    @Test("Files whose names start with a dot are hidden")
    func dotFileIsHidden() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.isHidden(try folder.writeImage(".secret.png")))
        #expect(!ViewerModel.isHidden(try folder.writeImage("visible.png")))
    }

    // MARK: - Content checks

    @Test("A valid image can be read", arguments: ["a.png", "b.jpg", "c.tiff", "d.bmp"])
    func readableImages(name: String) throws {
        let folder = try TemporaryFolder()
        let type: UTType = switch (name as NSString).pathExtension {
        case "jpg": .jpeg
        case "tiff": .tiff
        case "bmp": .bmp
        default: .png
        }
        let url = try folder.writeImage(name, type: type)
        #expect(ViewerModel.isReadableImage(url))
    }

    @Test("A file with only an image extension can't be read")
    func fakeImageIsNotReadable() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "This is not an image.")
        #expect(!ViewerModel.isReadableImage(url))
    }

    @Test("An SVG with <svg near the beginning can be read")
    func simpleSVGIsReadable() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.isReadableImage(try folder.writeText("a.svg", minimalSVG)))
    }

    @Test("An SVG with a long comment at the beginning can be read (<svg beyond 4KB)")
    func svgWithLongCommentIsReadable() throws {
        let folder = try TemporaryFolder()
        let comment = "<!-- " + String(repeating: "x", count: 10_000) + " -->\n"
        #expect(ViewerModel.isReadableImage(try folder.writeText("long.svg", comment + minimalSVG)))
    }

    @Test("An SVG saved as UTF-16 can be read", arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16SVGIsReadable(encoding: String.Encoding) throws {
        let folder = try TemporaryFolder()
        // Add a BOM (byte order mark) at the beginning
        let url = try folder.writeText("utf16.svg", "\u{FEFF}" + minimalSVG, encoding: encoding)
        #expect(ViewerModel.isReadableImage(url))
    }

    @Test("An SVG without a usable size isn't decoded for display (it would have no size to place)")
    func svgWithoutSizeIsNotDecoded() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("empty.svg", #"<svg xmlns="http://www.w3.org/2000/svg" width="0" height="0"></svg>"#)
        #expect(CanvasView.decodeImage(at: url) == nil)
    }

    @Test("A broken SVG that NSImage can't read isn't readable, and opening it warns instead of showing a blank window")
    func malformedSVGIsNotReadable() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("broken.svg", #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect"#)
        // The case this is about: <svg is there, but NSImage can't read the file (the canvas would show nothing)
        #expect(NSImage(contentsOf: url) == nil)
        #expect(CanvasView.decodeImage(at: url) == nil)
        #expect(!ViewerModel.isReadableImage(url))

        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        var warnings: [String] = []
        model.notesWarning = { warnings.append($0) }
        #expect(!model.open(url: url))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("broken.svg") == true)
    }

    /// Cuts an image file off where its pixel data would start: after a PNG's IHDR chunk, or before a JPEG's scan (SOS)
    private func headerOnly(_ name: String, type: UTType, in folder: TemporaryFolder) throws -> URL {
        let url = try folder.writeImage(name, type: type)
        let data = try Data(contentsOf: url)
        let end: Int
        if type == .png {
            end = 8 + 25   // The signature, then IHDR (length, type, 13 bytes of data, CRC)
        } else {
            end = try #require((0..<data.count - 1).first { data[$0] == 0xFF && data[$0 + 1] == 0xDA })
        }
        try data.prefix(end).write(to: url)
        return url
    }

    @Test("An image with only its header (no pixel data) isn't readable, and opening it warns instead of showing a blank window",
          arguments: ["header.png", "header.jpg"])
    func headerOnlyImageIsNotReadable(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try headerOnly(name, type: name.hasSuffix("png") ? .png : .jpeg, in: folder)
        // The case this is about: ImageIO knows the type, but the canvas can't decode the file
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) != nil)
        #expect(CGImageSourceGetCount(source) > 0)
        #expect(CanvasView.decodeImage(at: url) == nil)
        #expect(!ViewerModel.isReadableImage(url))

        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        var warnings: [String] = []
        model.notesWarning = { warnings.append($0) }
        #expect(!model.open(url: url))
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains(name) == true)
    }

    @Test("Still GIF and ICO images are readable", arguments: ["a.gif", "b.ico"])
    func gifAndIconAreReadable(name: String) throws {
        let folder = try TemporaryFolder()
        let url = name.hasSuffix("gif") ? try folder.writeImage(name, type: .gif)
                                        : try folder.writeIcon(name, sizes: [16, 32])
        #expect(ViewerModel.isReadableImage(url))
    }

    @Test("An .svg file without <svg can't be read")
    func svgWithoutTagIsNotReadable() throws {
        let folder = try TemporaryFolder()
        #expect(!ViewerModel.isReadableImage(try folder.writeText("bad.svg", "<html></html>")))
    }

    @Test("A bitmap named with an extension NSImage reads by (.svg, .ico, .icns) is read and shown as what it holds",
          arguments: ["photo.svg", "photo.ico", "photo.icns"])
    func mislabeledBitmapIsReadAsItsFormat(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 40, height: 20, type: .png)
        #expect(ViewerModel.isReadableImage(url))
        // Shown: read with ImageIO (NSImage goes by the extension and can't read it)
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.cgImage?.width == 40 && decoded.size == CGSize(width: 40, height: 20))
        #expect(ViewerModel.decodedImage(at: url, quarterTurns: 0, maxPixel: nil)?.width == 40)
    }

    @Test("An icon named .svg is read with ImageIO at its largest image (NSImage can't read it under that name)")
    func iconNamedSVGIsReadAsIcon() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeIcon("favicon.svg", sizes: [16, 64, 32])
        #expect(ViewerModel.isReadableImage(url))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.cgImage?.width == 64 && decoded.size == CGSize(width: 64, height: 64))
        #expect(ImageSize.pixelSize(of: url).map { $0.width } == 64)
    }

    @Test("A multi-page TIFF named .ico shows its primary page, and its size is that page's, not the largest")
    func multiPageBitmapNamedICOUsesPrimaryPage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImages("scan.ico", [try TestImage.make(width: 20, height: 10),
                                                      try TestImage.make(width: 80, height: 40)], type: .tiff)
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.cgImage?.width == 20)
        #expect(ImageSize.pixelSize(of: url).map { $0.width } == 20)
    }

    @Test("Real SVG and icon files are still read with NSImage")
    func realSVGAndIconAreReadWithNSImage() throws {
        let folder = try TemporaryFolder()
        let svg = try folder.writeText("a.svg", #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"/>"#)
        let icon = try folder.writeIcon("b.ico", sizes: [16, 32])
        for url in [svg, icon] {
            #expect(ImageFormat.isReadWithNSImage(url, source: CGImageSourceCreateWithURL(url as CFURL, nil)))
            #expect(CanvasView.decodeImage(at: url)?.cgImage == nil)
        }
    }
}
