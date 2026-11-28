import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 画像をコピー・テキストの読み取り・壁紙に設定・自動補正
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

    // MARK: - 画像をコピー

    @Test("コピーするデータは PNG と TIFF の両方で、回して見ている向きになっている")
    func pasteboardData() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png", width: 40, height: 20)
        let data = try #require(ViewerModel.pasteboardData(for: url, quarterTurns: 1))
        let png = try size(of: data.png)
        let tiff = try size(of: data.tiff)
        #expect(png.width == 20 && png.height == 40)
        #expect(tiff.width == 20 && tiff.height == 40)
    }

    @Test("読めないファイルはコピーしない")
    func pasteboardDataForUnreadableFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeText("broken.png", "dummy")
        #expect(ViewerModel.pasteboardData(for: url, quarterTurns: 0) == nil)
    }

    // MARK: - 壁紙に設定

    @Test("回していない JPEG・PNG も、元のファイルではなくコピーを壁紙にする（写真を動かしても壁紙が消えない）")
    func desktopPictureCopiesOriginal() throws {
        let folder = try TemporaryFolder()
        let jpeg = try folder.writeImage("a.jpg", type: .jpeg)
        let output = folder.url.appendingPathComponent("out", isDirectory: true)
        let file = try #require(ViewerModel.desktopPictureFile(for: jpeg, quarterTurns: 0, folder: output))
        #expect(file != jpeg)
        #expect(file.deletingLastPathComponent().standardizedFileURL == output.standardizedFileURL)
        #expect(file.pathExtension == "jpg")
        // 中身は元のファイルと同じ
        #expect(try Data(contentsOf: file) == Data(contentsOf: jpeg))
        // 元の写真を消しても、壁紙のファイルは残る
        try FileManager.default.removeItem(at: jpeg)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test("回しているときや、macOS がそのまま使えない形式は、向きを反映した HEIC を作る")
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

    @Test("前に作った壁紙のコピーは、新しい順に決まった数だけ残す（別のデスクトップで使っているかもしれない）")
    func desktopPictureKeepsRecentCopies() throws {
        let folder = try TemporaryFolder()
        let png = try folder.writeImage("a.png")
        let output = folder.url.appendingPathComponent("out", isDirectory: true)
        var made: [URL] = []
        for _ in 0..<5 {
            made.append(try #require(ViewerModel.desktopPictureFile(for: png, quarterTurns: 0, folder: output,
                                                                    keepCount: 3)))
            // 作った時刻で古さを見分けるので、少し間を空ける
            Thread.sleep(forTimeInterval: 0.05)
        }
        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: output.path))
        #expect(remaining == Set(made.suffix(3).map(\.lastPathComponent)))
    }

    // MARK: - テキストの読み取り

    @Test("画像の中の文字を読み取る")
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
        let text = NSAttributedString(string: "HELLO BIZEN", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 80),
            .foregroundColor: NSColor.black
        ])
        text.draw(at: NSPoint(x: 40, y: 50))
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(context.makeImage())

        let lines = TextRecognizer.recognize(in: image)
        let joined = lines.joined(separator: " ").uppercased()
        #expect(joined.contains("HELLO"))
        #expect(joined.contains("BIZEN"))
    }

    @Test("文字のない画像では、何も読み取らない")
    func noTextInPlainImage() throws {
        let image = try TestImage.make(width: 200, height: 100)
        #expect(TextRecognizer.recognize(in: image).isEmpty)
    }

    // MARK: - 自動補正

    @Test("自動補正をしても、大きさは変わらない")
    func autoEnhanceKeepsSize() throws {
        var settings = EditSettings()
        settings.autoEnhance = true
        let result = try #require(EditRenderer.render(try TestImage.make(width: 40, height: 20), settings))
        #expect(result.width == 40 && result.height == 20)
    }
}
