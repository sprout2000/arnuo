import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// 開けるファイルの判定（対応形式・隠しファイル・中身の確認）
@MainActor
@Suite("File support")
struct FileSupportTests {
    let model = ViewerModel()

    // MARK: - 対応形式

    @Test("対応形式の拡張子なら開ける（大文字・小文字を区別しない）",
          arguments: ["a.png", "b.JPG", "c.jpeg", "d.HeIc", "e.avif", "f.webp", "g.tif", "h.icns", "i.jxl", "j.JXL",
                     "k.jp2", "l.psd", "m.TGA", "n.dng", "o.CR3", "p.nef", "q.arw", "r.raf",
                     "s.jfif", "t.JPE", "u.apng", "v.heics", "w.avifs"])
    func supportedExtensions(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText(name, "dummy")
        #expect(model.isSupported(url))
    }

    @Test("対応していない拡張子は開けない", arguments: ["a.txt", "b.xcf", "c.pdf", "noextension"])
    func unsupportedExtensions(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText(name, "dummy")
        #expect(!model.isSupported(url))
    }

    @Test("拡張子が画像でも、フォルダは開けない")
    func folderIsNotSupported() throws {
        let folder = try TemporaryFolder()
        let url = try folder.makeFolder("photos.png")
        #expect(!model.isSupported(url))
    }

    @Test("存在しないファイルは開けない")
    func missingFileIsNotSupported() throws {
        let folder = try TemporaryFolder()
        #expect(!model.isSupported(folder.file("missing.png")))
    }

    // MARK: - 隠しファイル

    @Test("名前が「.」で始まるファイルは隠しファイル")
    func dotFileIsHidden() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.isHidden(try folder.writeImage(".secret.png")))
        #expect(!ViewerModel.isHidden(try folder.writeImage("visible.png")))
    }

    // MARK: - 中身の確認

    @Test("正しい画像は読める", arguments: ["a.png", "b.jpg", "c.tiff", "d.bmp"])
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

    @Test("拡張子だけ画像の文字のファイルは読めない")
    func fakeImageIsNotReadable() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("fake.png", "This is not an image.")
        #expect(!ViewerModel.isReadableImage(url))
    }

    @Test("SVG は先頭に <svg があれば読める")
    func simpleSVGIsReadable() throws {
        let folder = try TemporaryFolder()
        #expect(ViewerModel.isReadableImage(try folder.writeText("a.svg", minimalSVG)))
    }

    @Test("先頭に長いコメントがある SVG も読める（4KB を超える位置に <svg がある）")
    func svgWithLongCommentIsReadable() throws {
        let folder = try TemporaryFolder()
        let comment = "<!-- " + String(repeating: "x", count: 10_000) + " -->\n"
        #expect(ViewerModel.isReadableImage(try folder.writeText("long.svg", comment + minimalSVG)))
    }

    @Test("UTF-16 で保存された SVG も読める", arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian])
    func utf16SVGIsReadable(encoding: String.Encoding) throws {
        let folder = try TemporaryFolder()
        // 先頭に BOM（バイト順を表す印）を付ける
        let url = try folder.writeText("utf16.svg", "\u{FEFF}" + minimalSVG, encoding: encoding)
        #expect(ViewerModel.isReadableImage(url))
    }

    @Test("<svg がない .svg ファイルは読めない")
    func svgWithoutTagIsNotReadable() throws {
        let folder = try TemporaryFolder()
        #expect(!ViewerModel.isReadableImage(try folder.writeText("bad.svg", "<html></html>")))
    }
}
