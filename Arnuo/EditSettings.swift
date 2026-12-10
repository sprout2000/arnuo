import AppKit
import Foundation
import SwiftUI

// MARK: - 編集の設定

/// 編集画面のタブ
enum EditTab: String, CaseIterable, Identifiable {
    case crop, adjust, filter, markup, background

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .crop: "Crop & Rotate"
        case .adjust: "Adjustment"
        case .filter: "Filter"
        case .markup: "Markup"
        case .background: "Background"
        }
    }
}

/// マークアップの道具
enum MarkupTool: String, CaseIterable, Identifiable, Sendable {
    case pen, highlighter, eraser

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .eraser: "Eraser"
        }
    }

    var systemImage: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        }
    }
}

/// マークアップと背景の色
enum MarkupColor: String, CaseIterable, Identifiable, Sendable {
    case black, white, gray, red, orange, yellow, green, blue, purple

    var id: String { rawValue }

    /// 赤・緑・青（0〜1）
    var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .black: (red: 0, green: 0, blue: 0)
        case .white: (red: 1, green: 1, blue: 1)
        case .gray: (red: 0.5, green: 0.5, blue: 0.5)
        case .red: (red: 0.95, green: 0.2, blue: 0.2)
        case .orange: (red: 1, green: 0.6, blue: 0.1)
        case .yellow: (red: 1, green: 0.85, blue: 0.1)
        case .green: (red: 0.2, green: 0.75, blue: 0.3)
        case .blue: (red: 0.15, green: 0.45, blue: 0.95)
        case .purple: (red: 0.6, green: 0.3, blue: 0.85)
        }
    }

    var color: Color {
        let c = components
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }
}

/// 好きな色（sRGB の赤・緑・青、それぞれ 0〜1）。マークアップの色と、背景を置き換える色に使う
struct RGBColor: Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = RGBColor(red: 1, green: 1, blue: 1)
    static let red = RGBColor(preset: .red)

    /// 0〜1 の外の値は、0〜1 に収める
    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// あらかじめ用意した色（マークアップと同じ 9 色）から作る
    init(preset: MarkupColor) {
        let c = preset.components
        self.init(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
    }

    /// SwiftUI の色（macOS の「カラー」パネルで選んだ色など）から作る。sRGB に直せない色は nil
    init?(color: Color) {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

/// マークアップの 1 本の線
struct MarkupStroke: Equatable, Sendable, Identifiable {
    var id = UUID()
    var tool: MarkupTool
    var color: RGBColor
    /// 線の太さ。回転・反転・傾きの補正をした画像の、長い辺に対する割合
    var width: Double
    /// 通った点。回転・反転・傾きの補正をした画像の大きさに対する割合（左上が原点、切り抜く前）
    var points: [CGPoint]

    /// 蛍光ペンは半透明にする
    var opacity: Double { tool == .highlighter ? 0.4 : 1 }
}

/// 背景の扱い
enum BackgroundMode: String, CaseIterable, Identifiable, Sendable {
    case none, blur, remove, color

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .none: "As Is"
        case .blur: "Blur"
        case .remove: "Remove"
        case .color: "Replace"
        }
    }
}

/// 切り抜くときの縦横の比
enum CropAspect: String, CaseIterable, Identifiable, Sendable {
    case free, original, square, fourThree, threeTwo, sixteenNine

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .square: "Square"
        case .fourThree: "4:3"
        case .threeTwo: "3:2"
        case .sixteenNine: "16:9"
        }
    }

    /// 横長にしたときの「幅 ÷ 高さ」。自由なら nil
    /// - Parameter original: 元の画像（回転・反転・傾きの補正をしたもの）の幅 ÷ 高さ
    func ratio(original: CGFloat) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: original >= 1 ? original : 1 / original
        case .square: 1
        case .fourThree: 4.0 / 3.0
        case .threeTwo: 3.0 / 2.0
        case .sixteenNine: 16.0 / 9.0
        }
    }
}

/// フィルター（Core Image の写真効果）
enum EditFilter: String, CaseIterable, Identifiable, Sendable {
    case original, mono, tonal, noir, fade, chrome, process, transfer, instant, sepia

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .original: "Original"
        case .mono: "Mono"
        case .tonal: "Tonal"
        case .noir: "Noir"
        case .fade: "Fade"
        case .chrome: "Chrome"
        case .process: "Process"
        case .transfer: "Transfer"
        case .instant: "Instant"
        case .sepia: "Sepia"
        }
    }

    /// Core Image のフィルターの名前（「オリジナル」は nil）
    var filterName: String? {
        switch self {
        case .original: nil
        case .mono: "CIPhotoEffectMono"
        case .tonal: "CIPhotoEffectTonal"
        case .noir: "CIPhotoEffectNoir"
        case .fade: "CIPhotoEffectFade"
        case .chrome: "CIPhotoEffectChrome"
        case .process: "CIPhotoEffectProcess"
        case .transfer: "CIPhotoEffectTransfer"
        case .instant: "CIPhotoEffectInstant"
        case .sepia: "CISepiaTone"
        }
    }
}

/// 編集の内容。元の画像は変えず、保存するときにこの内容で書き出す
struct EditSettings: Equatable, Sendable {
    /// 右（時計回り）に 90° 回した回数
    var quarterTurns = 0
    var flipHorizontal = false
    var flipVertical = false
    /// 傾きの補正（度。正は時計回り。-45〜45）
    var straighten: Double = 0
    /// 切り抜く範囲。回転・反転・傾きの補正をした画像の大きさに対する割合（左上が原点、0〜1）
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var aspect: CropAspect = .free
    /// 縦横の比を決めたときに、縦長にするか
    var portrait = false

    /// 自動補正（明るさや色を、画像に合わせて自動で整える）
    var autoEnhance = false
    // 調整（-100〜100。周辺減光は 0〜100）
    var exposure: Double = 0
    var brightness: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var vignette: Double = 0
    var saturation: Double = 0
    var warmth: Double = 0
    var tint: Double = 0
    /// シャープネス（-100〜100。正は輪郭をくっきり、負はやわらかく）
    var sharpness: Double = 0

    var filter: EditFilter = .original
    /// フィルターの強さ（0〜1）
    var filterIntensity: Double = 1

    /// マークアップの線（描いた順）
    var strokes: [MarkupStroke] = []

    /// 背景（写っている人や物の後ろ）の扱い
    var background: BackgroundMode = .none
    /// 背景のぼかしの強さ（0〜100）
    var backgroundBlur: Double = 50
    /// 背景を置き換える色
    var backgroundColor: RGBColor = .white
}

extension EditSettings {
    /// 自動補正の分析にかかわる設定（背景の処理と、回転・反転・傾き）だけを残したもの。
    /// これが同じなら、分析の結果も同じなので使い回せる（明るさや色のスライダーは含まない）
    var autoEnhanceAnalysisKey: EditSettings {
        var key = EditSettings()
        key.quarterTurns = quarterTurns
        key.flipHorizontal = flipHorizontal
        key.flipVertical = flipVertical
        key.straighten = straighten
        key.background = background
        key.backgroundBlur = backgroundBlur
        key.backgroundColor = backgroundColor
        return key
    }
}
