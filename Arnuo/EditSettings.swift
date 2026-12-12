import AppKit
import Foundation
import SwiftUI

// MARK: - Edit settings

/// The tabs of the editor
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

    /// The icon shown instead of the name when the window is too narrow
    var systemImage: String {
        switch self {
        case .crop: "crop.rotate"
        case .adjust: "slider.horizontal.3"
        case .filter: "camera.filters"
        case .markup: "pencil.tip"
        case .background: "person.and.background.dotted"
        }
    }
}

/// Markup tools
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

/// Colors for markup and the background
enum MarkupColor: String, CaseIterable, Identifiable, Sendable {
    case black, white, gray, red, orange, yellow, green, blue, purple

    var id: String { rawValue }

    /// Red, green and blue (0 to 1)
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

/// Any color (sRGB red, green and blue, each 0 to 1). Used for markup and for the background replacement color
struct RGBColor: Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = RGBColor(red: 1, green: 1, blue: 1)
    static let red = RGBColor(preset: .red)

    /// Values outside 0 to 1 are clamped to 0 to 1
    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// Made from a preset color (the same 9 colors as markup)
    init(preset: MarkupColor) {
        let c = preset.components
        self.init(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
    }

    /// Made from a SwiftUI color (e.g. one chosen in macOS's Colors panel). nil if it can't be converted to sRGB
    init?(color: Color) {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
}

/// One markup stroke
struct MarkupStroke: Equatable, Sendable, Identifiable {
    var id = UUID()
    var tool: MarkupTool
    var color: RGBColor
    /// The line width, relative to the long side of the rotated, flipped and straightened image
    var width: Double
    /// The points it passed through, relative to the size of the rotated, flipped and straightened image (origin at the top left, before cropping)
    var points: [CGPoint]

    /// The highlighter is semi-transparent
    var opacity: Double { tool == .highlighter ? 0.4 : 1 }
}

/// What to do with the background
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

/// The aspect ratio for cropping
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

    /// Width ÷ height in landscape (for Original, the image's own: portrait for a portrait image). nil if free
    /// - Parameter original: Width ÷ height of the original image (rotated, flipped and straightened)
    func ratio(original: CGFloat) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: original
        case .square: 1
        case .fourThree: 4.0 / 3.0
        case .threeTwo: 3.0 / 2.0
        case .sixteenNine: 16.0 / 9.0
        }
    }
}

/// Filters (Core Image photo effects)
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

    /// The name of the Core Image filter (nil for Original)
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

/// The edits. The original image isn't changed; the copy is written with these edits when saving
struct EditSettings: Equatable, Sendable {
    /// The number of 90° turns to the right (clockwise)
    var quarterTurns = 0
    var flipHorizontal = false
    var flipVertical = false
    /// Straightening (degrees, positive is clockwise, -45 to 45)
    var straighten: Double = 0
    /// The crop rectangle, relative to the size of the rotated, flipped and straightened image (origin at the top left, 0 to 1)
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var aspect: CropAspect = .free
    /// Whether to use portrait orientation when an aspect ratio is chosen
    var portrait = false

    /// Auto Enhance (adjusts light and color to the image automatically)
    var autoEnhance = false
    // Adjustments (-100 to 100; vignette is 0 to 100)
    var exposure: Double = 0
    var brightness: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var vignette: Double = 0
    var saturation: Double = 0
    var warmth: Double = 0
    var tint: Double = 0
    /// Sharpness (-100 to 100; positive sharpens edges, negative softens)
    var sharpness: Double = 0

    var filter: EditFilter = .original
    /// The filter intensity (0 to 1)
    var filterIntensity: Double = 1

    /// Markup strokes (in the order drawn)
    var strokes: [MarkupStroke] = []

    /// What to do with the background (behind the people and objects in the photo)
    var background: BackgroundMode = .none
    /// The background blur strength (0 to 100)
    var backgroundBlur: Double = 50
    /// The background replacement color
    var backgroundColor: RGBColor = .white
}

extension EditSettings {
    /// Only the settings that affect the Auto Enhance analysis (background handling, rotation, flipping and straightening).
    /// If these are the same, the analysis result is the same and can be reused (the light and color sliders aren't included)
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
