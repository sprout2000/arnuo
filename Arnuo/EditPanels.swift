import AppKit
import SwiftUI

// MARK: - Controls on the right

/// Crop & Rotate: aspect ratio, rotation, flipping and straightening
struct CropPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Aspect Ratio").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                    ForEach(CropAspect.allCases) { aspect in
                        Button { session.setAspect(aspect) } label: {
                            Text(aspect.title)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(session.settings.aspect == aspect ? Color.accentColor : nil)
                        // The chosen one is shown only by its color: tell VoiceOver too
                        .accessibilityAddTraits(session.settings.aspect == aspect ? .isSelected : [])
                    }
                }
                Button { session.togglePortrait() } label: {
                    Label("Switch Portrait and Landscape", systemImage: "rectangle.portrait.rotate")
                }
                // Free, Square and Original (which follows the image's own orientation) have nothing to switch
                .disabled([.free, .square, .original].contains(session.settings.aspect))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Rotate and Flip").font(.headline)
                HStack(spacing: 8) {
                    iconButton("rotate.left", help: "Rotate Left") { session.rotate(by: -1) }
                    iconButton("rotate.right", help: "Rotate Right") { session.rotate(by: 1) }
                    iconButton("arrow.left.and.right.righttriangle.left.righttriangle.right",
                               help: "Flip Horizontal") { session.flipHorizontally() }
                    iconButton("arrow.up.and.down.righttriangle.up.righttriangle.down",
                               help: "Flip Vertical") { session.flipVertically() }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Straighten").font(.headline)
                    Spacer()
                    // With the language's decimal separator (e.g. 5,0° in German)
                    Text(verbatim: session.settings.straighten.formatted(.number.precision(.fractionLength(1))) + "°")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                // Through the session, so the markup strokes turn with the image
                Slider(value: Binding(get: { session.settings.straighten }, set: { session.setStraighten($0) }),
                       in: -45...45)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { session.setStraighten(0) })
                    // Name the slider and read its value as shown (by default it's read as a percentage of the range)
                    .accessibilityLabel("Straighten")
                    .accessibilityValue(Text(verbatim: session.settings.straighten
                        .formatted(.number.precision(.fractionLength(1))) + "°"))
            }
        }
    }

    private func iconButton(_ systemImage: String, help: LocalizedStringKey,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15))
                .frame(width: 40, height: 28)
        }
        .buttonStyle(.bordered)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Adjustment: sliders for light and color
struct AdjustPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle(isOn: $session.settings.autoEnhance) {
                Label("Auto Enhance", systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .toggleStyle(.button)
            .controlSize(.large)

            VStack(alignment: .leading, spacing: 10) {
                Text("Lighting").font(.headline)
                AdjustSlider(title: "Exposure", value: $session.settings.exposure)
                AdjustSlider(title: "Brightness", value: $session.settings.brightness)
                AdjustSlider(title: "Contrast", value: $session.settings.contrast)
                AdjustSlider(title: "Highlights", value: $session.settings.highlights)
                AdjustSlider(title: "Shadows", value: $session.settings.shadows)
                AdjustSlider(title: "Vignette", value: $session.settings.vignette, range: 0...100)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Color").font(.headline)
                AdjustSlider(title: "Saturation", value: $session.settings.saturation)
                AdjustSlider(title: "Warmth", value: $session.settings.warmth)
                AdjustSlider(title: "Tint", value: $session.settings.tint)
                AdjustSlider(title: "Sharpness", value: $session.settings.sharpness)
            }
            Text("Double-click a slider to reset it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A slider with its name and value. Double-click to reset it to 0
private struct AdjustSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: "\(Int(value.rounded()))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = 0 })
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(verbatim: "\(Int(value.rounded()))"))
        }
    }
}

/// Filter: choose from thumbnails, and change the intensity
struct FilterPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                ForEach(EditFilter.allCases) { filter in
                    ThumbnailChoice(title: filter.title, thumbnail: session.filterThumbnails[filter],
                                    isSelected: session.settings.filter == filter) {
                        session.settings.filter = filter
                    }
                }
            }
            // Match the thumbnails to the current edits when opened after cropping or adjusting
            .onAppear { session.scheduleFilterThumbnails() }
            if session.settings.filter != .original {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Intensity")
                        Spacer()
                        Text(verbatim: "\(Int((session.settings.filterIntensity * 100).rounded()))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $session.settings.filterIntensity, in: 0...1)
                        .accessibilityLabel("Intensity")
                        .accessibilityValue(Text(verbatim: "\(Int((session.settings.filterIntensity * 100).rounded()))"))
                }
            }
        }
    }
}

/// A button with a small thumbnail and a name (to choose a filter or background option). The chosen one has a border
private struct ThumbnailChoice: View {
    let title: LocalizedStringKey
    let thumbnail: CGImage?
    let isSelected: Bool
    /// Whether the thumbnail is being made (shows a spinner while there's none)
    var isLoading = false
    /// Whether to show transparent areas as a checkerboard (the Remove background thumbnail)
    var showsTransparency = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // The cell takes the column's width; the thumbnail fills it and is cut off
                // (laid out as an overlay, so a wide image or crop doesn't widen the cell)
                Color.clear
                    .frame(height: 80)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        ZStack {
                            if let thumbnail {
                                if showsTransparency { Checkerboard() }
                                Image(decorative: thumbnail, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color.secondary.opacity(0.15)
                                if isLoading { ProgressView().controlSize(.small) }
                            }
                        }
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 3))
                Text(title)
                    .font(.caption)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A white and gray checkerboard that shows transparent areas
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 8
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            for row in 0..<Int((size.height / cell).rounded(.up)) {
                for column in 0..<Int((size.width / cell).rounded(.up)) where (row + column) % 2 == 1 {
                    context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell,
                                             width: cell, height: cell)),
                                 with: .color(Color(white: 0.8)))
                }
            }
        }
    }
}

// MARK: - Markup

/// Markup: tool, color and size
struct MarkupPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Don't write back the same value (writing the current value back while the radio buttons are drawn isn't a change)
            Picker("Markup", selection: Binding(get: { session.markupTool },
                                                set: { if session.markupTool != $0 { session.markupTool = $0 } })) {
                ForEach(MarkupTool.allCases) { tool in
                    Label(tool.title, systemImage: tool.systemImage).tag(tool)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if session.markupTool != .eraser {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(.headline)
                    CustomizableColorSwatches(selection: $session.markupColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Size").font(.headline)
                        Spacer()
                        Text(verbatim: "\(Int(session.markupSize.rounded()))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $session.markupSize, in: 1...10, step: 1)
                        .accessibilityLabel("Size")
                        .accessibilityValue(Text(verbatim: "\(Int(session.markupSize.rounded()))"))
                }
            }

            HStack {
                // A stroke whose drag didn't end counts too
                Button("Undo") { session.undoStroke() }
                    .disabled(session.settings.strokes.isEmpty && session.currentStroke == nil)
                Button("Clear All Markup") { session.clearMarkup() }
                    .disabled(session.settings.strokes.isEmpty && session.currentStroke == nil)
            }
        }
    }
}

/// Chooses the markup color or the background replacement color: 9 preset color buttons and a rainbow button for any color.
/// The rainbow button opens macOS's Colors panel, and the color chosen there is used
private struct CustomizableColorSwatches: View {
    @Binding var selection: RGBColor

    private static let presets = MarkupColor.allCases.map { RGBColor(preset: $0) }

    var body: some View {
        SwatchGrid {
            ForEach(MarkupColor.allCases) { preset in
                let color = RGBColor(preset: preset)
                Swatch(color: color.color, name: preset.name, isSelected: selection == color) { selection = color }
            }
            CustomColorSwatch(customColor: Self.presets.contains(selection) ? nil : selection.color) {
                ColorPanel.shared.open(with: selection) { selection = $0 }
            }
        }
        // When the swatches disappear (switching tabs, tools or background options), disconnect and close the panel
        // (ViewerModel closes it when editing ends or the copy is saved)
        .onDisappear { ColorPanel.shared.close() }
    }
}

/// The rainbow button to choose any color. When a color other than the presets is chosen,
/// it gets a ring and shows that color in the center
private struct CustomColorSwatch: View {
    /// The chosen custom color (nil when a preset is chosen)
    let customColor: Color?
    let action: () -> Void

    private static let rainbow = AngularGradient(
        colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Self.rainbow)
                .overlay {
                    if let customColor {
                        Circle().fill(customColor)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.8), lineWidth: 1))
                            .padding(5)
                    }
                }
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: customColor != nil ? 3 : 0)
                    .padding(-4))
                .frame(width: 22, height: 22)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Other…")
        .accessibilityLabel("Other…")
    }
}

/// Connects macOS's Colors panel (one per app) to the markup or background color.
/// Receives each color change in the panel only while connected
@MainActor
final class ColorPanel: NSObject {
    static let shared = ColorPanel()

    private var onChange: ((RGBColor) -> Void)?

    private override init() { super.init() }

    /// Opens the panel with the current color and reports changed colors through onChange
    func open(with color: RGBColor, onChange: @escaping (RGBColor) -> Void) {
        let panel = NSColorPanel.shared
        // Set the current color before connecting (so the color set here isn't reported as a change)
        disconnect()
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green),
                              blue: CGFloat(color.blue), alpha: 1)
        self.onChange = onChange
        panel.setTarget(self)
        panel.setAction(#selector(colorDidChange(_:)))
        panel.orderFront(nil)
    }

    /// Disconnects and closes the panel. Does nothing unless a custom color is being chosen (connected)
    func close() {
        guard onChange != nil else { return }
        disconnect()
        NSColorPanel.shared.close()
    }

    /// Stops messages from the panel (it has only one target, so remove it only while connected)
    private func disconnect() {
        guard onChange != nil else { return }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        onChange = nil
    }

    @objc private func colorDidChange(_ sender: NSColorPanel) {
        guard let color = RGBColor(color: Color(nsColor: sender.color)) else { return }
        onChange?(color)
    }
}

/// Lays out the color buttons six per row
private struct SwatchGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
            content
        }
    }
}

/// A round color button. The chosen color has a ring around it
private struct Swatch: View {
    let color: Color
    /// The color's name, read by VoiceOver (the button shows only the color)
    let name: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .overlay(Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1))
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 0)
                    .padding(-4))
                .frame(width: 22, height: 22)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension MarkupColor {
    /// The color's name, for VoiceOver
    var name: String {
        switch self {
        case .black: String(localized: "Black")
        case .white: String(localized: "White")
        case .gray: String(localized: "Gray")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        }
    }
}

// MARK: - Background

/// Background: keep the people and objects in the photo, and blur, remove or replace the background
struct BackgroundPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                ForEach(BackgroundMode.allCases) { mode in
                    ThumbnailChoice(title: mode.title, thumbnail: thumbnail(for: mode),
                                    isSelected: session.settings.background == mode,
                                    isLoading: session.subjectState == .detecting,
                                    showsTransparency: mode == .remove) {
                        session.setBackground(mode)
                    }
                }
            }
            // The thumbnails need the subject mask, so start finding it when the tab opens
            .onAppear { session.prepareBackgroundThumbnails() }

            switch session.settings.background {
            case .none:
                EmptyView()
            case .blur:
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Strength").font(.headline)
                        Spacer()
                        Text(verbatim: "\(Int(session.settings.backgroundBlur.rounded()))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $session.settings.backgroundBlur, in: 0...100)
                        .accessibilityLabel("Strength")
                        .accessibilityValue(Text(verbatim: "\(Int(session.settings.backgroundBlur.rounded()))"))
                }
            case .remove:
                Text("Save as PNG, HEIC or TIFF to keep the background transparent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .color:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(.headline)
                    CustomizableColorSwatches(selection: $session.settings.backgroundColor)
                }
            }

            if session.settings.background != .none || session.subjectState == .notFound {
                switch session.subjectState {
                case .detecting:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finding the subject…").foregroundStyle(.secondary)
                    }
                case .notFound:
                    Label("No subject was found in this image.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                case .notStarted, .ready:
                    EmptyView()
                }
            }
        }
    }

    /// The thumbnail of a background option. If no subject was found, all of them show the original image
    private func thumbnail(for mode: BackgroundMode) -> CGImage? {
        if let thumbnail = session.backgroundThumbnails[mode] { return thumbnail }
        return session.subjectState == .notFound ? session.backgroundThumbnails[.none] : nil
    }
}
