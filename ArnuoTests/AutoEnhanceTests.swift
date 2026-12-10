import AppKit
import CoreImage
import Testing
@testable import Arnuo

/// 自動補正の分析を、スライダーを動かすたびには繰り返さないこと
@Suite("Auto enhance")
struct AutoEnhanceTests {
    /// 暗めのグラデーションの画像（自動補正で明るくなるように）
    private func darkGradient(width: Int = 64, height: Int = 48) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for x in 0..<width {
            let level = 0.05 + 0.3 * CGFloat(x) / CGFloat(width)
            context.setFillColor(red: level, green: level * 0.8, blue: level * 0.6, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        return try #require(context.makeImage())
    }

    /// 画像のピクセルの並び（同じ見た目かどうかを比べる）
    private func bytes(_ image: CGImage) throws -> Data {
        try #require(image.dataProvider?.data as Data?)
    }

    @Test("明るさや色・フィルター・切り抜きを変えても、分析の設定は変わらない")
    func keyIgnoresAdjustments() {
        var settings = EditSettings()
        settings.autoEnhance = true
        let key = settings.autoEnhanceAnalysisKey
        settings.exposure = 0.5
        settings.contrast = -0.3
        settings.saturation = 0.2
        settings.filter = .mono
        settings.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.01, points: [.zero])]
        #expect(settings.autoEnhanceAnalysisKey == key)
    }

    @Test("回転・反転・傾き・背景の処理を変えたら、分析し直す",
          arguments: [0, 1, 2, 3, 4])
    func keyFollowsGeometryAndBackground(change: Int) {
        let settings = EditSettings()
        var changed = settings
        switch change {
        case 0: changed.quarterTurns = 1
        case 1: changed.flipHorizontal = true
        case 2: changed.straighten = 5
        case 3: changed.background = .blur
        default: changed.backgroundColor = RGBColor(preset: .black)
        }
        #expect(changed.autoEnhanceAnalysisKey != settings.autoEnhanceAnalysisKey)
    }

    @Test("分析の結果を渡して描いても、その場で分析したのと同じ見た目になる")
    func cachedAnalysisMatchesFreshAnalysis() throws {
        let source = try darkGradient()
        var settings = EditSettings()
        settings.autoEnhance = true
        settings.exposure = 0.2
        let enhancement = EditRenderer.analyzeAutoEnhancement(source, settings, mask: nil)
        let fresh = try #require(EditRenderer.render(source, settings))
        let cached = try #require(EditRenderer.render(source, settings, enhancement: enhancement))
        #expect(try bytes(fresh) == bytes(cached))
    }

    @Test("自動補正がオフなら、分析の結果を渡しても補正しない")
    func analysisIsIgnoredWhenOff() throws {
        let source = try darkGradient()
        var on = EditSettings()
        on.autoEnhance = true
        let enhancement = EditRenderer.analyzeAutoEnhancement(source, on, mask: nil)
        let off = EditSettings()
        let plain = try #require(EditRenderer.render(source, off))
        let withAnalysis = try #require(EditRenderer.render(source, off, enhancement: enhancement))
        #expect(try bytes(plain) == bytes(withAnalysis))
    }
}
