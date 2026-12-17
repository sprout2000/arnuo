import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Whether ImageIO can write files in that format (the test is skipped where it can't)
private func canWrite(_ identifier: String) -> Bool {
    let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
    return types.contains(identifier)
}

/// Formats added later (JPEG 2000, Photoshop, TGA and camera RAW)
@Suite("Additional formats")
struct AdditionalFormatTests {
    // MARK: - Open dialog and Finder

    @Test("JPEG 2000, Photoshop, TGA and RAW are among the types the Open dialog accepts")
    func newTypesAreSelectable() {
        let identifiers = Set(ViewerModel.supportedTypes.map(\.identifier))
        let expected: Set<String> = ["public.jpeg-2000", "com.adobe.photoshop-image", "com.truevision.tga-image"]
        let missing = expected.subtracting(identifiers)
        #expect(missing.isEmpty)
    }

    @Test("The Open dialog accepts the supported RAW extensions (by extension, not the whole RAW type)")
    func supportedRawIsSelectable() throws {
        for ext in ViewerModel.rawExtensions {
            let type = try #require(UTType(filenameExtension: ext))
            #expect(ViewerModel.supportedTypes.contains { type.conforms(to: $0) }, "\(ext)")
        }
        #expect(!ViewerModel.supportedTypes.contains(.rawImage))
    }

    @Test("Info.plist lists the alternate and RAW extensions")
    func infoPlistListsExtensions() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Support/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        let types = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let extensions = Set(types.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] })
        let missing = ViewerModel.alternateExtensions.union(ViewerModel.rawExtensions).subtracting(extensions)
        #expect(missing.isEmpty)
        let contentTypes = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        #expect(!contentTypes.contains("public.camera-raw-image"))
    }

    @Test("Every extension of a declared type is opened, or greyed out in the Open dialog")
    func declaredTypesExtensionsAreSupported() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Support/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        let types = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let declared = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }.compactMap { UTType($0) }
        // The Open dialog's types made from extensions bring nothing new, so check the declared ones and the dialog's
        for type in declared + ViewerModel.supportedTypes {
            for ext in type.tags[.filenameExtension] ?? [] {
                let ext = ext.lowercased()
                if ViewerModel.excludedExtensions.contains(ext) {
                    #expect(!OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/a.\(ext)")), "\(ext)")
                } else {
                    #expect(ViewerModel.supportedExtensions.contains(ext), "\(type.identifier): \(ext)")
                }
            }
        }
    }

    @Test("The Open dialog lets supported files and folders be chosen, but not compressed SVG or Olympus ORI")
    func openPanelFilter() {
        #expect(OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/a.svg")))
        #expect(OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/DSCF0001.HIF")))
        #expect(!OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/a.SVGZ")))
        #expect(!OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/P1010001.ORI")))
        #expect(OpenPanelFilter.enables(URL(fileURLWithPath: "/tmp/photos.svgz", isDirectory: true)))
    }

    @Test("HEIF, BMP and JPEG 2000 files with the .hif, .dib and .j2c extensions can be read",
          arguments: [("DSCF0001.HIF", "public.heic"), ("a.dib", "com.microsoft.bmp"), ("a.j2c", "public.jpeg-2000")])
    func readsOtherDeclaredExtensions(name: String, identifier: String) throws {
        guard canWrite(identifier) else { return }
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 40, height: 20, type: try #require(UTType(identifier)))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == [name])
    }

    @Test("Major camera RAW formats are handled together as RAW types", arguments: ["dng", "cr2", "nef", "arw"])
    func rawExtensionsConformToRawImage(ext: String) throws {
        let type = try #require(UTType(filenameExtension: ext))
        #expect(type.conforms(to: .rawImage))
    }

    @Test("The other extensions (jfif, jpe, apng, heics, avifs and JPEG 2000's) are accepted by the Open dialog too",
          arguments: ["jfif", "jpe", "apng", "heics", "avifs", "hif", "dib", "jp2", "j2k", "jpf", "jpx", "j2c"])
    func alternateExtensionsAreSelectable(ext: String) throws {
        let type = try #require(UTType(filenameExtension: ext))
        #expect(ViewerModel.supportedTypes.contains { type.conforms(to: $0) })
    }

    @Test("JPEG files with the .jfif and .jpe extensions can be read", arguments: ["photo.jfif", "photo.jpe"])
    func readsJPEGWithAlternateExtension(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 40, height: 20, type: .jpeg)
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(ImageInfo.formatName(of: url) == "JPEG")
    }

    @Test("APNG files with the .apng extension are read as animated images")
    func readsAPNGExtension() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.apng")
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.isAnimated)
    }

    @Test("All RAW extensions are supported formats")
    func rawExtensionsAreSupported() {
        let missing = ViewerModel.rawExtensions.subtracting(ViewerModel.supportedExtensions)
        #expect(missing.isEmpty)
    }

    // MARK: - Format names

    @Test("JPEG 2000 extensions are shown as JPEG 2000", arguments: ["a.jp2", "b.j2k", "c.jpf", "d.jpx", "e.j2c"])
    func formatNameForJPEG2000Extensions(name: String) throws {
        let folder = try TemporaryFolder()
        // Even for a file whose content can't be read, the name comes from the extension
        #expect(ImageInfo.formatName(of: try folder.writeText(name, "dummy")) == "JPEG 2000")
    }

    // MARK: - Loading

    @Test("Loads a JPEG 2000 image and shows the format name", .enabled(if: canWrite("public.jpeg-2000")))
    func decodesJPEG2000() throws {
        try expectDecodes(name: "photo.jp2", identifier: "public.jpeg-2000", formatName: "JPEG 2000")
    }

    @Test("Loads a Photoshop image and shows the format name", .enabled(if: canWrite("com.adobe.photoshop-image")))
    func decodesPhotoshop() throws {
        try expectDecodes(name: "design.psd", identifier: "com.adobe.photoshop-image", formatName: "PSD")
    }

    @Test("Loads a TGA image and shows the format name", .enabled(if: canWrite("com.truevision.tga-image")))
    func decodesTGA() throws {
        try expectDecodes(name: "texture.tga", identifier: "com.truevision.tga-image", formatName: "TGA")
    }

    @Test("Photoshop thumbnails are made from the full image, not the small embedded one",
          .enabled(if: canWrite("com.adobe.photoshop-image")))
    func photoshopThumbnailUsesFullImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("design.psd", type: try #require(UTType("com.adobe.photoshop-image")))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(Thumbnailer.makesThumbnailFromImage(source))
    }

    @Test("The folder listing includes JPEG 2000, Photoshop, TGA and RAW files")
    func folderListingIncludesNewFormats() throws {
        let folder = try TemporaryFolder()
        for name in ["a.png", "b.jp2", "c.psd", "d.tga", "e.dng", "f.CR3", "g.txt"] {
            try folder.writeText(name, "dummy")
        }
        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["a.png", "b.jp2", "c.psd", "d.tga", "e.dng", "f.CR3"])
    }

    /// Checks that an image written with ImageIO loads at its original size with the right format name
    private func expectDecodes(name: String, identifier: String, formatName: String) throws {
        let folder = try TemporaryFolder()
        let type = try #require(UTType(identifier))
        let url = try folder.writeImage(name, width: 40, height: 20, type: type)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(ImageInfo.formatName(of: url) == formatName)
    }
}
