import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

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

    @Test("シャープネスを上げると境目がくっきりし、下げるとやわらかくなる（0 なら元のまま）")
    func sharpness() throws {
        // 左半分が暗い灰色、右半分が明るい灰色。シャープネスは画像の大きさに対する割合で効くので、大きめにする
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        context.setFillColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        let image = try #require(context.makeImage())

        // 境目のすぐ左（暗い側）の明るさ
        func edge(_ sharpness: Double) throws -> Int {
            var settings = EditSettings()
            settings.sharpness = sharpness
            let result = try #require(EditRenderer.render(image, settings))
            #expect(result.width == 400 && result.height == 200)
            return try pixel(result, x: 199, y: 100).red
        }
        let plain = try edge(0)
        #expect(try edge(100) < plain)    // 暗い側は、より暗くなる
        #expect(try edge(-100) > plain)   // ぼけて、明るい側と混ざる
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

    // MARK: - マークアップ

    @Test("ペンで描いた線が、画像に描き込まれる")
    func penStrokeIsDrawn() throws {
        var settings = EditSettings()
        // 右半分（青）の上に、赤い縦線を引く
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isRed(try pixel(result, x: 30, y: 10)))
        #expect(isBlue(try pixel(result, x: 37, y: 10)))
    }

    @Test("線は、切り抜いたあとの画像でも同じものの上に描かれる")
    func strokeFollowsCrop() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)   // 右半分（青）だけにする
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 20)
        #expect(isRed(try pixel(result, x: 10, y: 10)))   // 切り抜いた画像の中央
        #expect(isBlue(try pixel(result, x: 2, y: 10)))
    }

    @Test("画面に表示するときは、線を描き込まない（画面の側で重ねて描く）")
    func previewOmitsMarkup() throws {
        var settings = EditSettings()
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, drawsMarkup: false))
        #expect(isBlue(try pixel(result, x: 30, y: 10)))
    }

    @Test("位置を右に回すと、左上は右上に、右上は右下に移る")
    func rotatedPoint() {
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0, y: 0), clockwiseTurns: 1) == CGPoint(x: 1, y: 0))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 1, y: 0), clockwiseTurns: 1) == CGPoint(x: 1, y: 1))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0, y: 0), clockwiseTurns: -1) == CGPoint(x: 0, y: 1))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0.2, y: 0.3), clockwiseTurns: 4) == CGPoint(x: 0.2, y: 0.3))
    }

    @Test("画像を回したり裏返したりすると、マークアップの線も一緒に動く")
    @MainActor
    func strokesFollowRotationAndFlip() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let session = EditSession(url: url, quarterTurns: 0)
        session.settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.01, points: [CGPoint(x: 0, y: 0)])]
        session.rotate(by: 1)
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 1, y: 0)])
        session.flipHorizontally()
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 0, y: 0)])
        session.flipVertically()
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 0, y: 1)])
    }

    @Test("「元に戻す」で最後の線が消え、「すべて消去」で全部消える")
    @MainActor
    func undoAndClearMarkup() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.drawMarkup(at: CGPoint(x: 0.1, y: 0.1))
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.endMarkup()
        session.drawMarkup(at: CGPoint(x: 0.8, y: 0.8))
        session.endMarkup()
        #expect(session.settings.strokes.count == 2)
        #expect(session.settings.strokes.first?.points.count == 2)
        session.undoStroke()
        #expect(session.settings.strokes.count == 1)
        session.clearMarkup()
        #expect(session.settings.strokes.isEmpty)
    }

    @Test("消しゴムでなぞった線だけが消える")
    @MainActor
    func eraserRemovesTouchedStroke() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [
            MarkupStroke(tool: .pen, color: .red, width: 0.01, points: [CGPoint(x: 0.1, y: 0.1)]),
            MarkupStroke(tool: .pen, color: RGBColor(preset: .blue), width: 0.01, points: [CGPoint(x: 0.9, y: 0.9)])
        ]
        session.markupTool = .eraser
        session.drawMarkup(at: CGPoint(x: 0.1, y: 0.1))
        session.endMarkup()
        #expect(session.settings.strokes.map(\.color) == [RGBColor(preset: .blue)])
    }

    @Test("マークアップは、用意した色以外の好きな色でも描ける")
    @MainActor
    func customMarkupColor() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        let custom = RGBColor(red: 0.27, green: 0.52, blue: 0.79)
        session.markupTool = .pen
        session.markupColor = custom
        session.drawMarkup(at: CGPoint(x: 0.5, y: 0.5))
        session.endMarkup()
        #expect(session.settings.strokes.map(\.color) == [custom])
    }

    // MARK: - 背景

    /// 左半分が白（写っているもの）、右半分が黒（背景）の範囲の画像
    private func leftHalfMask(width: Int = 40, height: Int = 20) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return try #require(context.makeImage())
    }

    @Test("背景を置き換えると、写っているものはそのままで、背景だけが選んだ色になる")
    func replaceBackground() throws {
        var settings = EditSettings()
        settings.background = .color
        settings.backgroundColor = .white
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        let background = try pixel(result, x: 35, y: 10)
        #expect(background.red > 230 && background.green > 230 && background.blue > 230)
    }

    @Test("背景は、用意した 9 色以外の好きな色にも置き換えられる")
    func replaceBackgroundWithCustomColor() throws {
        var settings = EditSettings()
        settings.background = .color
        settings.backgroundColor = RGBColor(red: 0x45 / 255.0, green: 0x85 / 255.0, blue: 0xCA / 255.0)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        let background = try pixel(result, x: 35, y: 10)
        #expect(abs(Int(background.red) - 0x45) <= 6)
        #expect(abs(Int(background.green) - 0x85) <= 6)
        #expect(abs(Int(background.blue) - 0xCA) <= 6)
    }

    @Test("好きな色は 0〜1 に収め、用意した色や SwiftUI の色からも作れる")
    func rgbColor() throws {
        let clamped = RGBColor(red: -0.5, green: 0.5, blue: 2)
        #expect(clamped == RGBColor(red: 0, green: 0.5, blue: 1))
        #expect(RGBColor(preset: .white) == .white)
        let blue = MarkupColor.blue.components
        #expect(RGBColor(preset: .blue) == RGBColor(red: Double(blue.red), green: Double(blue.green), blue: Double(blue.blue)))
        let roundTrip = try #require(RGBColor(color: RGBColor(red: 0.27, green: 0.52, blue: 0.79).color))
        #expect(abs(roundTrip.red - 0.27) < 0.001)
        #expect(abs(roundTrip.green - 0.52) < 0.001)
        #expect(abs(roundTrip.blue - 0.79) < 0.001)
    }

    @Test("範囲が見つかっていなければ、背景は変えない")
    func backgroundWithoutMask() throws {
        var settings = EditSettings()
        settings.background = .color
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: nil))
        #expect(isBlue(try pixel(result, x: 35, y: 10)))
    }

    @Test("JPEG で保存するときは、透明な部分を白にする")
    func jpegFlattensTransparency() throws {
        var settings = EditSettings()
        settings.background = .remove
        let removed = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        let flattened = try #require(ViewerModel.flattenedOnWhite(removed))
        let background = try pixel(flattened, x: 35, y: 10)
        #expect(background.red > 230 && background.green > 230 && background.blue > 230)
        #expect(isRed(try pixel(flattened, x: 5, y: 10)))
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
