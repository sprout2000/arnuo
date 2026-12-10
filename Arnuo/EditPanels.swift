import SwiftUI

// MARK: - 右側の操作

/// 「トリミングと回転」: 縦横の比・回転・反転・傾きの補正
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
                    }
                }
                Button { session.togglePortrait() } label: {
                    Label("Switch Portrait and Landscape", systemImage: "rectangle.portrait.rotate")
                }
                .disabled(session.settings.aspect == .free || session.settings.aspect == .square)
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
                    Text(verbatim: String(format: "%.1f°", session.settings.straighten))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $session.settings.straighten, in: -45...45)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { session.settings.straighten = 0 })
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

/// 「調整」: 明るさと色のスライダー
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
            }
            Text("Double-click a slider to reset it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 名前と値を添えたスライダー。ダブルクリックで 0 に戻す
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
        }
    }
}

/// 「フィルター」: 見本を並べて選ぶ。強さも変えられる
struct FilterPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                ForEach(EditFilter.allCases) { filter in
                    let selected = session.settings.filter == filter
                    Button {
                        session.settings.filter = filter
                    } label: {
                        VStack(spacing: 4) {
                            Group {
                                if let thumbnail = session.filterThumbnails[filter] {
                                    Image(decorative: thumbnail, scale: 1)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Color.secondary.opacity(0.15)
                                }
                            }
                            .frame(height: 80)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 3))
                            Text(filter.title)
                                .font(.caption)
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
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
                }
            }
        }
    }
}

// MARK: - マークアップ

/// 「マークアップ」: 道具・色・太さ
struct MarkupPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Markup", selection: $session.markupTool) {
                ForEach(MarkupTool.allCases) { tool in
                    Label(tool.title, systemImage: tool.systemImage).tag(tool)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if session.markupTool != .eraser {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(.headline)
                    ColorSwatches(selection: $session.markupColor)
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
                }
            }

            HStack {
                Button("Undo") { session.undoStroke() }
                    .disabled(session.settings.strokes.isEmpty)
                Button("Clear All Markup") { session.clearMarkup() }
                    .disabled(session.settings.strokes.isEmpty)
            }
        }
    }
}

/// 色を選ぶ丸いボタンの並び（マークアップの色）
private struct ColorSwatches: View {
    @Binding var selection: MarkupColor

    var body: some View {
        SwatchGrid {
            ForEach(MarkupColor.allCases) { color in
                Swatch(color: color.color, isSelected: selection == color) { selection = color }
            }
        }
    }
}

/// 背景を置き換える色を選ぶ。用意した 9 色の丸いボタンと、
/// 好きな色を macOS の「カラー」パネルで選ぶボタン
private struct BackgroundColorSwatches: View {
    @Binding var selection: RGBColor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwatchGrid {
                ForEach(MarkupColor.allCases) { preset in
                    let color = RGBColor(preset: preset)
                    Swatch(color: color.color, isSelected: selection == color) { selection = color }
                }
            }
            // 押すと「カラー」パネルが開く。今の色を表示するので、用意した色以外を選んだときもここで分かる
            ColorPicker("Color", selection: Binding(get: { selection.color },
                                                    set: { if let color = RGBColor(color: $0) { selection = color } }),
                        supportsOpacity: false)
                .labelsHidden()
        }
    }
}

/// 色の丸いボタンを 6 個ずつ並べる
private struct SwatchGrid<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
            content
        }
    }
}

/// 色の丸いボタン。選んでいる色は、まわりに輪を付ける
private struct Swatch: View {
    let color: Color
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
    }
}

// MARK: - 背景

/// 「背景」: 写っている人や物はそのままにして、背景をぼかす・消す・置き換える
struct BackgroundPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Background", selection: Binding(get: { session.settings.background },
                                                    set: { session.setBackground($0) })) {
                ForEach(BackgroundMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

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
                }
            case .remove:
                Text("Save as PNG, HEIC or TIFF to keep the background transparent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .color:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(.headline)
                    BackgroundColorSwatches(selection: $session.settings.backgroundColor)
                }
            }

            if session.settings.background != .none {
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
}
