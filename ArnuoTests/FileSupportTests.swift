import AppKit
import Foundation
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

    @Test("An .svg file without <svg can't be read")
    func svgWithoutTagIsNotReadable() throws {
        let folder = try TemporaryFolder()
        #expect(!ViewerModel.isReadableImage(try folder.writeText("bad.svg", "<html></html>")))
    }
}
