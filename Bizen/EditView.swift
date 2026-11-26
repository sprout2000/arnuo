import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - 編集の設定

/// 編集画面のタブ
enum EditTab: String, CaseIterable, Identifiable {
    case crop, adjust, filter

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .crop: "Crop & Rotate"
        case .adjust: "Adjustment"
        case .filter: "Filter"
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

    var filter: EditFilter = .original
    /// フィルターの強さ（0〜1）
    var filterIntensity: Double = 1
}

// MARK: - 描画（Core Image）

/// 編集の内容を画像に反映する。表示用の小さな画像にも、保存用の元の大きさの画像にも同じ処理を使う
enum EditRenderer {
    /// Core Image の描画に使う（GPU を使う。複数のスレッドから使っても安全）
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    /// 編集した画像を作る
    /// - Parameter applyCrop: 切り抜くか（「トリミングと回転」のタブでは、切り抜く前の画像に枠を重ねて表示する）
    static func render(_ source: CGImage, _ settings: EditSettings, applyCrop: Bool = true) -> CGImage? {
        var image = geometry(CIImage(cgImage: source), settings)
        if applyCrop { image = cropped(image, to: settings.crop) }
        image = colorAdjusted(image, settings)
        image = filtered(image, settings)
        image = vignetted(image, settings)
        let space = (source.colorSpace?.model == .rgb ? source.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
    }

    /// 回転・反転・傾きの補正をした画像（切り抜く前）。左下が原点になるようにそろえる
    static func geometry(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        var image = normalized(input.oriented(orientations[((settings.quarterTurns % 4) + 4) % 4]))
        if settings.flipHorizontal { image = normalized(image.oriented(.upMirrored)) }
        if settings.flipVertical { image = normalized(image.oriented(.downMirrored)) }
        if settings.straighten != 0 {
            // 回したうえで、四隅に余白が出ないよう拡大し、元と同じ大きさに切り抜く
            let w = image.extent.width
            let h = image.extent.height
            let angle = CGFloat(settings.straighten) * .pi / 180
            let c = abs(cos(angle))
            let s = abs(sin(angle))
            let scale = max((w * c + h * s) / w, (w * s + h * c) / h)
            // Core Image は左下が原点で、正の角度は反時計回り。時計回りにするので角度の符号を反転する
            let transform = CGAffineTransform(translationX: w / 2, y: h / 2)
                .rotated(by: -angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -w / 2, y: -h / 2)
            image = image.clampedToExtent().transformed(by: transform)
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return image
    }

    /// 切り抜く（範囲は左上が原点の割合）
    static func cropped(_ image: CIImage, to crop: CGRect) -> CIImage {
        let w = image.extent.width
        let h = image.extent.height
        let rect = CGRect(x: image.extent.minX + crop.minX * w,
                          y: image.extent.minY + (1 - crop.maxY) * h,
                          width: crop.width * w, height: crop.height * h)
            .integral.intersection(image.extent)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return image }
        return normalized(image.cropped(to: rect))
    }

    /// 明るさと色の調整
    static func colorAdjusted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        var image = input
        if settings.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(settings.exposure / 50)              // ±2 EV
            image = filter.outputImage ?? image
        }
        if settings.highlights < 0 || settings.shadows != 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.highlightAmount = Float(1 + min(0, settings.highlights) / 100)   // 暗くする: 1 → 0
            filter.shadowAmount = Float(settings.shadows / 100)                     // -1〜1
            image = filter.outputImage ?? image
        }
        if settings.highlights > 0 {
            // 明るい部分を持ち上げる
            let t = CGFloat(settings.highlights / 100)
            let filter = CIFilter.toneCurve()
            filter.inputImage = image
            filter.point0 = CGPoint(x: 0, y: 0)
            filter.point1 = CGPoint(x: 0.25, y: 0.25)
            filter.point2 = CGPoint(x: 0.5, y: 0.5 + 0.04 * t)
            filter.point3 = CGPoint(x: 0.75, y: 0.75 + 0.12 * t)
            filter.point4 = CGPoint(x: 1, y: 1)
            image = filter.outputImage ?? image
        }
        if settings.brightness != 0 || settings.contrast != 0 || settings.saturation != 0 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.brightness = Float(settings.brightness / 400)      // ±0.25
            filter.contrast = Float(1 + settings.contrast / 200)      // 0.5〜1.5
            filter.saturation = Float(1 + settings.saturation / 100)  // 0〜2
            image = filter.outputImage ?? image
        }
        if settings.warmth != 0 || settings.tint != 0 {
            // 写真の白がもっと高い色温度の光で写ったものとみなすと、暖かい（黄色い）色になる
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = image
            filter.neutral = CIVector(x: 6500 + CGFloat(settings.warmth) * 30, y: CGFloat(settings.tint))
            filter.targetNeutral = CIVector(x: 6500, y: 0)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    /// フィルター。強さが 1 未満なら、元の画像と混ぜる
    static func filtered(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard let name = settings.filter.filterName, settings.filterIntensity > 0,
              let filter = CIFilter(name: name) else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return input }
        guard settings.filterIntensity < 1 else { return output }
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = input
        mix.targetImage = output
        mix.time = Float(settings.filterIntensity)
        return mix.outputImage?.cropped(to: input.extent) ?? output
    }

    /// 周辺減光（四隅を暗くする）
    static func vignetted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard settings.vignette > 0 else { return input }
        let filter = CIFilter.vignette()
        filter.inputImage = input
        filter.intensity = Float(settings.vignette / 100 * 1.5)
        filter.radius = 1.5
        return filter.outputImage?.cropped(to: input.extent) ?? input
    }

    /// 左下が (0, 0) になるように動かす
    static func normalized(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// 元の大きさの画像に編集を反映して保存する（元のファイルは変えない）
    static func export(from url: URL, settings: EditSettings, to destination: URL, format: ExportFormat) -> Bool {
        guard let decoded = CanvasView.decodeImage(at: url),
              let source = decoded.cgImage
                ?? decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let edited = render(source, settings) else { return false }
        return ViewerModel.writeImage(edited, metadataFrom: url, to: destination, format: format)
    }

    /// 縦横の比を決めたときの、切り抜く範囲。いまの範囲の中心を保ち、画像に収まるいちばん大きな範囲にする
    /// - Parameters:
    ///   - ratio: 切り抜く範囲の「幅 ÷ 高さ」（ピクセルで）
    ///   - imageAspect: 画像の「幅 ÷ 高さ」
    static func cropRect(ratio: CGFloat, imageAspect: CGFloat, around current: CGRect) -> CGRect {
        // 割合で表したときの「幅 ÷ 高さ」
        let normalizedRatio = ratio / imageAspect
        var width: CGFloat = 1
        var height = width / normalizedRatio
        if height > 1 {
            height = 1
            width = normalizedRatio
        }
        var x = current.midX - width / 2
        var y = current.midY - height / 2
        x = min(max(x, 0), 1 - width)
        y = min(max(y, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// 画像をスレッドをまたいで渡すための入れ物（作ったあとは変えない）
struct SendableImage: @unchecked Sendable {
    let cgImage: CGImage
}

// MARK: - 編集中の状態

/// 1 枚の画像を編集している間の状態。表示用に縮めた画像で、編集の結果をすぐに描き直す
@MainActor
final class EditSession: ObservableObject {
    let url: URL
    /// 編集を始めたときの内容（「リセット」で戻す先）
    let initialSettings: EditSettings

    @Published var settings: EditSettings {
        didSet { if settings != oldValue { scheduleRender() } }
    }
    @Published var tab: EditTab = .crop {
        didSet { if tab != oldValue { scheduleRender() } }
    }
    /// 表示する画像（「トリミングと回転」のタブでは切り抜く前のもの）
    @Published private(set) var preview: CGImage?
    /// フィルターの見本（小さな画像）
    @Published private(set) var filterThumbnails: [EditFilter: CGImage] = [:]
    /// 画像を読み込めなかったか
    @Published private(set) var failedToLoad = false

    /// 表示用に縮めた元の画像
    private var source: SendableImage?
    private var isRendering = false
    private var needsRender = false

    /// 表示用の画像の長い辺のピクセル数
    nonisolated static let previewPixelLength = 2048

    var hasChanges: Bool { settings != initialSettings }

    init(url: URL, quarterTurns: Int) {
        self.url = url
        var initial = EditSettings()
        initial.quarterTurns = ((quarterTurns % 4) + 4) % 4
        initialSettings = initial
        settings = initial
        load()
    }

    private func load() {
        let url = url
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> SendableImage? in
                guard let decoded = CanvasView.decodeImage(at: url, maxPixel: EditSession.previewPixelLength),
                      let cgImage = decoded.cgImage
                        ?? decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
                return SendableImage(cgImage: cgImage)
            }.value
            guard let self else { return }
            guard let loaded else {
                self.failedToLoad = true
                return
            }
            self.source = loaded
            self.scheduleRender()
            self.makeFilterThumbnails()
        }
    }

    /// 編集の内容が変わったら描き直す。描いている途中なら、終わってから最新の内容でもう一度描く
    private func scheduleRender() {
        needsRender = true
        guard !isRendering else { return }
        startRender()
    }

    private func startRender() {
        guard let source, needsRender else { return }
        needsRender = false
        isRendering = true
        let settings = settings
        let applyCrop = tab != .crop
        Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) { () -> SendableImage? in
                EditRenderer.render(source.cgImage, settings, applyCrop: applyCrop).map(SendableImage.init)
            }.value
            guard let self else { return }
            self.isRendering = false
            if let rendered { self.preview = rendered.cgImage }
            if self.needsRender { self.startRender() }
        }
    }

    /// フィルターの見本を作る（小さく縮めた元の画像に、それぞれのフィルターをかける）
    private func makeFilterThumbnails() {
        guard let source else { return }
        let quarterTurns = settings.quarterTurns
        Task { [weak self] in
            let thumbnails = await Task.detached(priority: .utility) { () -> [(EditFilter, SendableImage)] in
                guard let small = ViewerModel.scaled(source.cgImage, maxPixel: 160) else { return [] }
                return EditFilter.allCases.compactMap { filter in
                    var settings = EditSettings()
                    settings.quarterTurns = quarterTurns
                    settings.filter = filter
                    return EditRenderer.render(small, settings).map { (filter, SendableImage(cgImage: $0)) }
                }
            }.value
            guard let self else { return }
            for (filter, image) in thumbnails { self.filterThumbnails[filter] = image.cgImage }
        }
    }

    // MARK: 操作

    func reset() {
        settings = initialSettings
    }

    /// 回転・反転の後の画像の「幅 ÷ 高さ」（表示用の画像から求める）
    var geometryAspect: CGFloat {
        guard let source else { return 1 }
        let w = CGFloat(source.cgImage.width)
        let h = CGFloat(source.cgImage.height)
        guard w > 0, h > 0 else { return 1 }
        return settings.quarterTurns % 2 == 0 ? w / h : h / w
    }

    func rotate(by delta: Int) {
        settings.quarterTurns = ((settings.quarterTurns + delta) % 4 + 4) % 4
        resetCropToAspect()
        makeFilterThumbnails()   // 見本の向きも合わせる
    }

    func flipHorizontally() {
        settings.flipHorizontal.toggle()
        // 切り抜く範囲も、画像と一緒に裏返す
        settings.crop.origin.x = 1 - settings.crop.maxX
    }

    func flipVertically() {
        settings.flipVertical.toggle()
        settings.crop.origin.y = 1 - settings.crop.maxY
    }

    func setAspect(_ aspect: CropAspect) {
        settings.aspect = aspect
        applyAspect()
    }

    func togglePortrait() {
        settings.portrait.toggle()
        applyAspect()
    }

    /// 縦横の比に合わせて、切り抜く範囲を決め直す（自由なら何もしない）
    private func applyAspect() {
        guard let ratio = currentCropRatio else { return }
        settings.crop = EditRenderer.cropRect(ratio: ratio, imageAspect: geometryAspect, around: settings.crop)
    }

    /// 回したあとなど、切り抜く範囲を画像全体に戻す（縦横の比を決めていれば、それに合わせる）
    private func resetCropToAspect() {
        settings.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        applyAspect()
    }

    /// いまの縦横の比（ピクセルでの「幅 ÷ 高さ」）。自由なら nil
    var currentCropRatio: CGFloat? {
        guard let ratio = settings.aspect.ratio(original: geometryAspect) else { return nil }
        return settings.portrait ? 1 / ratio : ratio
    }
}

// MARK: - 編集画面

/// 編集画面。左に画像、右にタブごとの操作を並べる
struct EditView: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var session: EditSession
    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                EditPreview(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView {
                    sidePanel
                        .padding(16)
                }
                .frame(width: 300)
                .background(.bar)
            }
        }
        .confirmationDialog("Discard your edits?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) { model.endEditing() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Reset") { session.reset() }
                .disabled(!session.hasChanges)
            Spacer()
            Picker("Edit", selection: $session.tab) {
                ForEach(EditTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            Button("Cancel") {
                if session.hasChanges {
                    confirmingDiscard = true
                } else {
                    model.endEditing()
                }
            }
            .keyboardShortcut(.cancelAction)
            Button("Save as Copy…") { model.saveEditedCopy() }
                .buttonStyle(.borderedProminent)
                .disabled(session.preview == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private var sidePanel: some View {
        switch session.tab {
        case .crop: CropPanel(session: session)
        case .adjust: AdjustPanel(session: session)
        case .filter: FilterPanel(session: session)
        }
    }
}

/// 編集中の画像。「トリミングと回転」のタブでは、切り抜く範囲の枠を重ねる
private struct EditPreview: View {
    @ObservedObject var session: EditSession

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            ZStack {
                if let preview = session.preview {
                    let imageSize = CGSize(width: preview.width, height: preview.height)
                    let rect = Self.fittedRect(imageSize, in: CGRect(origin: .zero, size: area).insetBy(dx: 24, dy: 24))
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    if session.tab == .crop {
                        CropOverlay(session: session, imageRect: rect)
                    }
                } else if session.failedToLoad {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(width: area.width, height: area.height)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
    }

    /// 領域に収まるよう縦横の比を保って縮めた、画像の位置と大きさ
    static func fittedRect(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / size.width, area.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }
}

/// 切り抜く範囲の枠。四隅（縦横の比が自由なら、辺も）をドラッグして大きさを、内側をドラッグして位置を変える
private struct CropOverlay: View {
    @ObservedObject var session: EditSession
    /// 画面上の画像の位置と大きさ
    let imageRect: CGRect

    /// ドラッグを始めたときの範囲
    @State private var dragStart: CGRect?

    /// つまむ場所（左・右・上・下のどの辺を動かすか）
    private struct Handle: Hashable {
        var left = false, right = false, top = false, bottom = false
    }

    /// いちばん小さい範囲（画像の大きさに対する割合）
    private static let minimumSize: CGFloat = 0.05

    private var cropRect: CGRect {
        let c = session.settings.crop
        return CGRect(x: imageRect.minX + c.minX * imageRect.width,
                      y: imageRect.minY + c.minY * imageRect.height,
                      width: c.width * imageRect.width,
                      height: c.height * imageRect.height)
    }

    var body: some View {
        let rect = cropRect
        ZStack {
            // 範囲の外を暗くする
            Path { path in
                path.addRect(imageRect)
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // 三分割の線と枠
            Path { path in
                for i in 1...2 {
                    let x = rect.minX + rect.width * CGFloat(i) / 3
                    let y = rect.minY + rect.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: rect.minY))
                    path.addLine(to: CGPoint(x: x, y: rect.maxY))
                    path.move(to: CGPoint(x: rect.minX, y: y))
                    path.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.5)
            .allowsHitTesting(false)

            Rectangle()
                .path(in: rect)
                .stroke(Color.white, lineWidth: 1.5)
                .allowsHitTesting(false)

            // 内側をドラッグして動かす
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: max(rect.width - 24, 1), height: max(rect.height - 24, 1))
                .position(x: rect.midX, y: rect.midY)
                .gesture(dragGesture(nil))

            ForEach(handles, id: \.self) { handle in
                handleView(handle)
                    .position(position(of: handle, in: rect))
                    .gesture(dragGesture(handle))
            }
        }
    }

    /// 表示するつまみ。縦横の比を決めているときは四隅だけ
    private var handles: [Handle] {
        var result = [
            Handle(left: true, top: true), Handle(right: true, top: true),
            Handle(left: true, bottom: true), Handle(right: true, bottom: true)
        ]
        if session.currentCropRatio == nil {
            result += [Handle(left: true), Handle(right: true), Handle(top: true), Handle(bottom: true)]
        }
        return result
    }

    private func position(of handle: Handle, in rect: CGRect) -> CGPoint {
        let x = handle.left ? rect.minX : handle.right ? rect.maxX : rect.midX
        let y = handle.top ? rect.minY : handle.bottom ? rect.maxY : rect.midY
        return CGPoint(x: x, y: y)
    }

    private func handleView(_ handle: Handle) -> some View {
        let isCorner = (handle.left || handle.right) && (handle.top || handle.bottom)
        let horizontal = handle.top || handle.bottom
        return RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: isCorner ? 14 : (horizontal ? 24 : 5), height: isCorner ? 14 : (horizontal ? 5 : 24))
            .shadow(color: .black.opacity(0.4), radius: 1)
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
    }

    private func dragGesture(_ handle: Handle?) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = dragStart ?? session.settings.crop
                if dragStart == nil { dragStart = start }
                guard imageRect.width > 0, imageRect.height > 0 else { return }
                let dx = value.translation.width / imageRect.width
                let dy = value.translation.height / imageRect.height
                if let handle {
                    session.settings.crop = resized(start, handle: handle, dx: dx, dy: dy)
                } else {
                    var moved = start.offsetBy(dx: dx, dy: dy)
                    moved.origin.x = min(max(moved.minX, 0), 1 - moved.width)
                    moved.origin.y = min(max(moved.minY, 0), 1 - moved.height)
                    session.settings.crop = moved
                }
            }
            .onEnded { _ in dragStart = nil }
    }

    /// つまみを動かしたあとの範囲（反対側の辺や角は動かさない）
    private func resized(_ start: CGRect, handle: Handle, dx: CGFloat, dy: CGFloat) -> CGRect {
        let minimum = Self.minimumSize
        var left = start.minX, right = start.maxX, top = start.minY, bottom = start.maxY
        if handle.left { left = min(max(start.minX + dx, 0), right - minimum) }
        if handle.right { right = max(min(start.maxX + dx, 1), left + minimum) }
        if handle.top { top = min(max(start.minY + dy, 0), bottom - minimum) }
        if handle.bottom { bottom = max(min(start.maxY + dy, 1), top + minimum) }

        guard let ratio = session.currentCropRatio else {
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        // 縦横の比を保つ（割合で表した「幅 ÷ 高さ」）。幅に合わせて高さを決め、はみ出すなら縮める
        let normalizedRatio = ratio / session.geometryAspect
        var width = right - left
        var height = width / normalizedRatio
        let anchorX = handle.left ? start.maxX : start.minX
        let anchorY = handle.top ? start.maxY : start.minY
        let maxWidth = handle.left ? anchorX : 1 - anchorX
        let maxHeight = handle.top ? anchorY : 1 - anchorY
        if height > maxHeight {
            height = maxHeight
            width = height * normalizedRatio
        }
        if width > maxWidth {
            width = maxWidth
            height = width / normalizedRatio
        }
        let x = handle.left ? anchorX - width : anchorX
        let y = handle.top ? anchorY - height : anchorY
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

// MARK: - 右側の操作

/// 「トリミングと回転」: 縦横の比・回転・反転・傾きの補正
private struct CropPanel: View {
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
private struct AdjustPanel: View {
    @ObservedObject var session: EditSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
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
private struct FilterPanel: View {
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
