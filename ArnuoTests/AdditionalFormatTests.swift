import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// ImageIO でその形式のファイルを書き出せるか（書き出せない環境では、そのテストを行わない）
private func canWrite(_ identifier: String) -> Bool {
    let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
    return types.contains(identifier)
}

/// 後から加えた形式（JPEG 2000・Photoshop・TGA・カメラの RAW）
@Suite("Additional formats")
struct AdditionalFormatTests {
    // MARK: - 開く画面・Finder

    @Test("JPEG 2000・Photoshop・TGA・RAW は「開く」の画面で選べる種類に入っている")
    func newTypesAreSelectable() {
        let identifiers = Set(ViewerModel.supportedTypes.map(\.identifier))
        let expected: Set<String> = ["public.jpeg-2000", "com.adobe.photoshop-image",
                                     "com.truevision.tga-image", "public.camera-raw-image"]
        let missing = expected.subtracting(identifiers)
        #expect(missing.isEmpty)
    }

    @Test("主なカメラの RAW は、RAW の種類としてまとめて扱われる", arguments: ["dng", "cr2", "nef", "arw"])
    func rawExtensionsConformToRawImage(ext: String) throws {
        let type = try #require(UTType(filenameExtension: ext))
        #expect(type.conforms(to: .rawImage))
    }

    @Test("別の拡張子（jfif・jpe・apng・heics・avifs）も「開く」の画面で選べる",
          arguments: ["jfif", "jpe", "apng", "heics", "avifs"])
    func alternateExtensionsAreSelectable(ext: String) throws {
        let type = try #require(UTType(filenameExtension: ext))
        #expect(ViewerModel.supportedTypes.contains { type.conforms(to: $0) })
    }

    @Test("拡張子が .jfif・.jpe の JPEG を読める", arguments: ["photo.jfif", "photo.jpe"])
    func readsJPEGWithAlternateExtension(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage(name, width: 40, height: 20, type: .jpeg)
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(ImageInfo.formatName(of: url) == "JPEG")
    }

    @Test("拡張子が .apng の APNG は、コマ送りする画像として読む")
    func readsAPNGExtension() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.apng")
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.isAnimated)
    }

    @Test("RAW の拡張子は、すべて対応形式に入っている")
    func rawExtensionsAreSupported() {
        let missing = ViewerModel.rawExtensions.subtracting(ViewerModel.supportedExtensions)
        #expect(missing.isEmpty)
    }

    // MARK: - 形式の名前

    @Test("JPEG 2000 の拡張子は「JPEG 2000」と表示する", arguments: ["a.jp2", "b.j2k", "c.jpf", "d.jpx"])
    func formatNameForJPEG2000Extensions(name: String) throws {
        let folder = try TemporaryFolder()
        // 中身の読めないファイルでも、拡張子から名前を決める
        #expect(ImageInfo.formatName(of: try folder.writeText(name, "dummy")) == "JPEG 2000")
    }

    // MARK: - 読み込み

    @Test("JPEG 2000 の画像を読み込み、形式の名前を表示する", .enabled(if: canWrite("public.jpeg-2000")))
    func decodesJPEG2000() throws {
        try expectDecodes(name: "photo.jp2", identifier: "public.jpeg-2000", formatName: "JPEG 2000")
    }

    @Test("Photoshop の画像を読み込み、形式の名前を表示する", .enabled(if: canWrite("com.adobe.photoshop-image")))
    func decodesPhotoshop() throws {
        try expectDecodes(name: "design.psd", identifier: "com.adobe.photoshop-image", formatName: "PSD")
    }

    @Test("TGA の画像を読み込み、形式の名前を表示する", .enabled(if: canWrite("com.truevision.tga-image")))
    func decodesTGA() throws {
        try expectDecodes(name: "texture.tga", identifier: "com.truevision.tga-image", formatName: "TGA")
    }

    @Test("Photoshop のサムネイルは、埋め込みの小さな画像ではなく元の画像から作る",
          .enabled(if: canWrite("com.adobe.photoshop-image")))
    func photoshopThumbnailUsesFullImage() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("design.psd", type: try #require(UTType("com.adobe.photoshop-image")))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(Thumbnailer.makesThumbnailFromImage(source))
    }

    @Test("フォルダの一覧に、JPEG 2000・Photoshop・TGA・RAW のファイルも入る")
    func folderListingIncludesNewFormats() throws {
        let folder = try TemporaryFolder()
        for name in ["a.png", "b.jp2", "c.psd", "d.tga", "e.dng", "f.CR3", "g.txt"] {
            try folder.writeText(name, "dummy")
        }
        let names = try #require(ViewerModel.imageFiles(in: folder.url)).map(\.lastPathComponent)
        #expect(names == ["a.png", "b.jp2", "c.psd", "d.tga", "e.dng", "f.CR3"])
    }

    /// ImageIO で書き出した画像を、元の大きさで読み込めて、形式の名前が正しいことを確かめる
    private func expectDecodes(name: String, identifier: String, formatName: String) throws {
        let folder = try TemporaryFolder()
        let type = try #require(UTType(identifier))
        let url = try folder.writeImage(name, width: 40, height: 20, type: type)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.size == CGSize(width: 40, height: 20))
        #expect(ImageInfo.formatName(of: url) == formatName)
    }
}
