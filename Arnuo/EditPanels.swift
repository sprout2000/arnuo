import AppKit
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
                AdjustSlider(title: "Sharpness", value: $session.settings.sharpness)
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
                    ThumbnailChoice(title: filter.title, thumbnail: session.filterThumbnails[filter],
                                    isSelected: session.settings.filter == filter) {
                        session.settings.filter = filter
                    }
                }
            }
            // トリミングや調整を変えてから開いたときに、見本を今の編集の内容に合わせる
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
                }
            }
        }
    }
}

/// 見本の小さな画像と名前を並べたボタン（フィルターと背景の扱いを選ぶ）。選んでいるものは枠を付ける
private struct ThumbnailChoice: View {
    let title: LocalizedStringKey
    let thumbnail: CGImage?
    let isSelected: Bool
    /// 見本を作っている途中か（見本がないあいだ、くるくる回る印を出す）
    var isLoading = false
    /// 透明な部分を市松模様で見せるか（背景を消す見本）
    var showsTransparency = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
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
                .frame(height: 80)
                .frame(maxWidth: .infinity)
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

/// 透明な部分を示す、白と灰色の市松模様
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

// MARK: - マークアップ

/// 「マークアップ」: 道具・色・太さ
struct MarkupPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 同じ値は書き戻さない（ラジオボタンが表示のときに今の値を書き戻しても、変更にしない）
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

/// マークアップの色と、背景を置き換える色を選ぶ。用意した 9 色の丸いボタンと、好きな色を選ぶ虹色の丸いボタン。
/// 虹色のボタンを押すと macOS の「カラー」パネルが開き、そこで選んだ色になる
private struct CustomizableColorSwatches: View {
    @Binding var selection: RGBColor

    private static let presets = MarkupColor.allCases.map { RGBColor(preset: $0) }

    var body: some View {
        SwatchGrid {
            ForEach(Array(Self.presets.enumerated()), id: \.offset) { _, color in
                Swatch(color: color.color, isSelected: selection == color) { selection = color }
            }
            CustomColorSwatch(customColor: Self.presets.contains(selection) ? nil : selection.color) {
                ColorPanel.shared.open(with: selection) { selection = $0 }
            }
        }
        // 色を選ぶところが見えなくなったとき（タブや道具、背景の扱いを切り替えたとき）は、パネルとのつながりを切って閉じる
        // （編集を閉じるときと保存するときは、ViewerModel が閉じる）
        .onDisappear { ColorPanel.shared.close() }
    }
}

/// 好きな色を選ぶ虹色の丸いボタン。用意した色以外を選んでいるときは、
/// 輪を付けて、真ん中にその色を表示する
private struct CustomColorSwatch: View {
    /// 選んでいる好きな色（用意した色を選んでいるときは nil）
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

/// macOS の「カラー」パネル（アプリで 1 つ）と、マークアップや背景の色をつなぐ。
/// パネルで色を変えるたびに、つないでいる間だけ受け取る
@MainActor
final class ColorPanel: NSObject {
    static let shared = ColorPanel()

    private var onChange: ((RGBColor) -> Void)?

    private override init() { super.init() }

    /// パネルを今の色で開き、変わった色を onChange で受け取る
    func open(with color: RGBColor, onChange: @escaping (RGBColor) -> Void) {
        let panel = NSColorPanel.shared
        // 今の色を先に設定してからつなぐ（自分で設定した色を、変わった色として受け取らないように）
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

    /// つながりを切って、パネルを閉じる。好きな色を選んでいないとき（つないでいないとき）は何もしない
    func close() {
        guard onChange != nil else { return }
        disconnect()
        NSColorPanel.shared.close()
    }

    /// パネルからの知らせを止める（パネルの送り先は 1 つなので、つないでいるときだけ外す）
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
            // 見本を作るには、写っている人や物の範囲が要る。タブを開いたら探しはじめる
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

    /// 背景の扱いの見本。写っている人や物が見つからなかったときは、どれも元の画像のまま
    private func thumbnail(for mode: BackgroundMode) -> CGImage? {
        if let thumbnail = session.backgroundThumbnails[mode] { return thumbnail }
        return session.subjectState == .notFound ? session.backgroundThumbnails[.none] : nil
    }
}
