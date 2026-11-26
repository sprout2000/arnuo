import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 編集（トリミング・回転・反転・調整・フィルター）
@Suite("Edit")
struct EditTests {
    /// 左半分が赤、右半分が青の画像
    private func twoColorImage(width: Int = 40, height: Int = 20) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try #require(context.makeImage())
    }

    /// 左上を原点とした位置の色（0〜255）
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> (red: Int, green: Int, blue: Int) {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        let offset = (y * width + x) * 4
        return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
    }

    private func isRed(_ color: (red: Int, green: Int, blue: Int)) -> Bool {
        color.red > 180 && color.blue < 80
    }

    private func isBlue(_ color: (red: Int, green: Int, blue: Int)) -> Bool {
        color.blue > 180 && color.red < 80
    }

    // MARK: - 回転・反転・切り抜き

    @Test("何も変えなければ、元と同じ大きさ")
    func noChangeKeepsSize() throws {
        let image = try twoColorImage()
        let result = try #require(EditRenderer.render(image, EditSettings()))
        #expect(result.width == 40 && result.height == 20)
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        #expect(isBlue(try pixel(result, x: 35, y: 10)))
    }

    @Test("右に回すと縦横が入れ替わり、左側にあったものが上に来る")
    func rotateRight() throws {
        var settings = EditSettings()
        settings.quarterTurns = 1
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 40)
        #expect(isRed(try pixel(result, x: 10, y: 5)))
        #expect(isBlue(try pixel(result, x: 10, y: 35)))
    }

    @Test("左右に反転すると、左右の色が入れ替わる")
    func flipHorizontal() throws {
        var settings = EditSettings()
        settings.flipHorizontal = true
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isBlue(try pixel(result, x: 5, y: 10)))
        #expect(isRed(try pixel(result, x: 35, y: 10)))
    }

    @Test("切り抜くと、その範囲の大きさになる")
    func cropLeftHalf() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 20)
        #expect(isRed(try pixel(result, x: 10, y: 10)))
    }

    @Test("「トリミングと回転」のタブでは、切り抜く前の画像を表示する")
    func previewWithoutCrop() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, applyCrop: false))
        #expect(result.width == 40 && result.height == 20)
    }

    @Test("傾きを補正しても、大きさは変わらない（四隅に余白が出ないよう拡大する）")
    func straightenKeepsSize() throws {
        var settings = EditSettings()
        settings.straighten = 10
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
        // 四隅も透明にならない
        let corner = try pixel(result, x: 0, y: 0)
        #expect(corner.red + corner.green + corner.blue > 100)
    }

    // MARK: - 調整・フィルター

    @Test("調整しても、大きさは変わらない")
    func adjustmentsKeepSize() throws {
        var settings = EditSettings()
        settings.exposure = 30
        settings.contrast = 20
        settings.highlights = 50
        settings.shadows = -40
        settings.saturation = -50
        settings.warmth = 40
        settings.vignette = 60
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
    }

    @Test("彩度を最小にすると、白黒になる")
    func desaturate() throws {
        var settings = EditSettings()
        settings.saturation = -100
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        let color = try pixel(result, x: 5, y: 10)
        #expect(abs(color.red - color.green) < 12 && abs(color.green - color.blue) < 12)
    }

    @Test("モノのフィルターで白黒になり、強さ 0 なら元のまま")
    func monoFilter() throws {
        var settings = EditSettings()
        settings.filter = .mono
        let mono = try #require(EditRenderer.render(try twoColorImage(), settings))
        let gray = try pixel(mono, x: 5, y: 10)
        #expect(abs(gray.red - gray.green) < 12 && abs(gray.green - gray.blue) < 12)

        settings.filterIntensity = 0
        let original = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isRed(try pixel(original, x: 5, y: 10)))
    }

    @Test("どのフィルターでも、大きさは変わらない", arguments: EditFilter.allCases)
    func everyFilterKeepsSize(filter: EditFilter) throws {
        var settings = EditSettings()
        settings.filter = filter
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
    }

    // MARK: - 縦横の比

    @Test("縦横の比を決めると、画像に収まるいちばん大きな範囲になる")
    func cropRectForAspect() {
        // 横長（2:1）の画像を正方形に
        let square = EditRenderer.cropRect(ratio: 1, imageAspect: 2, around: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(abs(square.width - 0.5) < 0.0001 && abs(square.height - 1) < 0.0001)
        #expect(abs(square.minX - 0.25) < 0.0001)
        // 端に寄った範囲でも、画像からはみ出さない
        let edge = EditRenderer.cropRect(ratio: 1, imageAspect: 2, around: CGRect(x: 0.9, y: 0, width: 0.1, height: 1))
        #expect(edge.maxX <= 1.0001)
    }

    @Test("「オリジナル」の比は、縦長の画像でも横長として返す")
    func originalAspectRatio() {
        #expect(CropAspect.original.ratio(original: 2) == 2)
        #expect(CropAspect.original.ratio(original: 0.5) == 2)
        #expect(CropAspect.free.ratio(original: 2) == nil)
    }

    // MARK: - 保存

    @Test("編集した画像を、元の大きさから作って保存する（元のファイルは変えない）")
    func exportEditedCopy() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 400, height: 200)
        let destination = folder.file("a-edited.jpg")
        var settings = EditSettings()
        settings.quarterTurns = 1
        settings.crop = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        #expect(EditRenderer.export(from: source, settings: settings, to: destination, format: .jpeg))

        let output = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 200)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 200)
        // 元のファイルはそのまま
        let original = try #require(CGImageSourceCreateWithURL(source as CFURL, nil))
        let originalProps = try #require(CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any])
        #expect(originalProps[kCGImagePropertyPixelWidth] as? Int == 400)
    }

    @Test("編集の内容を保存するときの名前には「-edited」を付ける")
    func editedFileName() {
        let url = URL(fileURLWithPath: "/tmp/photo.png")
        #expect(ViewerModel.exportFileName(for: url, format: .jpeg, size: nil, suffix: "-edited") == "photo-edited.jpg")
    }
}
