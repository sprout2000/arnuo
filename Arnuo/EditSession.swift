import AppKit
import SwiftUI

// MARK: - 編集中の状態

/// 1 枚の画像を編集している間の状態。表示用に縮めた画像で、編集の結果をすぐに描き直す
@MainActor
final class EditSession: ObservableObject {
    let url: URL
    /// 元のファイルを開いたまま持っておく（編集中に名前を変えられたり、削除されたりしても保存できるように）
    let original: OriginalFile
    /// 編集を始めたときの内容（「リセット」で戻す先）
    let initialSettings: EditSettings

    @Published var settings: EditSettings {
        didSet {
            guard settings != oldValue else { return }
            scheduleRender()
            // 見本を表示しているタブで設定を変えたら（フィルターの強さ、背景の強さや色など）、見本も合わせる
            if tab == .filter { scheduleFilterThumbnails() }
            if tab == .background { scheduleBackgroundThumbnails() }
        }
    }
    @Published var tab: EditTab = .crop {
        didSet { if tab != oldValue { scheduleRender() } }
    }
    /// 表示する画像（「トリミングと回転」のタブでは切り抜く前のもの）
    @Published private(set) var preview: CGImage?
    /// フィルターの見本（小さな画像）
    @Published private(set) var filterThumbnails: [EditFilter: CGImage] = [:]
    /// 背景の扱いの見本（小さな画像）。写っている人や物の範囲が見つかるまでは「そのまま」だけ
    @Published private(set) var backgroundThumbnails: [BackgroundMode: CGImage] = [:]
    /// 背景の見本を表示しようとしたか（画像を読み込む前でも、読み込み終えたら作る）
    private var wantsBackgroundThumbnails = false
    /// いまの見本を作ったときの設定（背景の扱いを除く）と、範囲があったか。同じなら作り直さない
    private var backgroundThumbnailKey: (settings: EditSettings, hasMask: Bool)?
    private var isMakingBackgroundThumbnails = false
    private var needsBackgroundThumbnails = false
    /// フィルターの見本を作ったときの設定（フィルターを除く）と、範囲を使ったか。同じなら作り直さない
    private var filterThumbnailKey: (settings: EditSettings, hasMask: Bool)?
    private var isMakingFilterThumbnails = false
    private var needsFilterThumbnails = false
    /// 画像を読み込めなかったか
    @Published private(set) var failedToLoad = false
    /// 編集した画像を保存している途中か（その間は編集できない）
    @Published var isSaving = false

    // マークアップの道具（編集の内容ではなく、画面の状態）
    @Published var markupTool: MarkupTool = .pen
    @Published var markupColor: RGBColor = .red
    /// 線の太さ（1〜10）
    @Published var markupSize: Double = 4
    /// 描いている途中の線（描き終えたら、編集の内容に加える）
    @Published private(set) var currentStroke: MarkupStroke?

    /// 写っている人や物の範囲を見つける処理の状態
    enum SubjectState { case notStarted, detecting, ready, notFound }
    @Published private(set) var subjectState: SubjectState = .notStarted
    private var subjectMask: SendableImage?
    /// 自動補正の分析結果と、分析したときの設定（autoEnhanceAnalysisKey）・背景の範囲があったか。
    /// 設定が同じあいだは、スライダーを動かしても分析し直さない
    private var autoEnhancement: (key: EditSettings, hasMask: Bool, value: AutoEnhancement)?

    /// いまの設定で使える自動補正の分析結果（分析し直しが必要なら nil）
    var currentAutoEnhancement: AutoEnhancement? {
        guard let autoEnhancement, autoEnhancement.key == settings.autoEnhanceAnalysisKey,
              autoEnhancement.hasMask == (subjectMask != nil) else { return nil }
        return autoEnhancement.value
    }

    /// 表示用に縮めた元の画像
    private var source: SendableImage?
    private var isRendering = false
    private var needsRender = false

    /// 表示用の画像の長い辺のピクセル数
    nonisolated static let previewPixelLength = 2048

    var hasChanges: Bool { settings != initialSettings }

    init(url: URL, quarterTurns: Int) {
        self.url = url
        original = OriginalFile(url: url)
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
                      let cgImage = decoded.processingImage else { return nil }
                return SendableImage(cgImage: cgImage)
            }.value
            guard let self else { return }
            guard let loaded else {
                self.failedToLoad = true
                return
            }
            self.source = loaded
            self.scheduleRender()
            self.scheduleFilterThumbnails()
            if self.wantsBackgroundThumbnails { self.prepareBackgroundThumbnails() }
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
        let mask = subjectMask
        let cached = currentAutoEnhancement
        Task { [weak self] in
            let (rendered, enhancement) = await Task.detached(priority: .userInitiated) {
                () -> (SendableImage?, AutoEnhancement?) in
                // 自動補正の分析は、分析にかかわる設定が変わったときだけ行う
                var enhancement = cached
                if settings.autoEnhance, enhancement == nil {
                    enhancement = EditRenderer.analyzeAutoEnhancement(source.cgImage, settings, mask: mask?.cgImage)
                }
                // マークアップの線は、画面の側で重ねて描く（描いている途中の線と同じ見た目にするため）
                let image = EditRenderer.render(source.cgImage, settings, applyCrop: applyCrop,
                                                mask: mask?.cgImage, drawsMarkup: false,
                                                enhancement: enhancement).map(SendableImage.init)
                return (image, enhancement)
            }.value
            guard let self else { return }
            self.isRendering = false
            if let enhancement, cached == nil {
                self.autoEnhancement = (settings.autoEnhanceAnalysisKey, mask != nil, enhancement)
            }
            if let rendered { self.preview = rendered.cgImage }
            if self.needsRender { self.startRender() }
        }
    }

    /// フィルターの見本を、いまの編集の内容で作り直す（「フィルター」のタブを表示したときなど）。
    /// 作っている途中なら、終わってから最新の内容でもう一度作る
    func scheduleFilterThumbnails() {
        needsFilterThumbnails = true
        guard !isMakingFilterThumbnails else { return }
        makeFilterThumbnails()
    }

    /// フィルターの見本を作る。表示している画像と同じになるよう、いまの編集の内容
    /// （トリミング・回転・調整・マークアップ・背景・フィルターの強さ）に、それぞれのフィルターを当てる
    private func makeFilterThumbnails() {
        guard let source, needsFilterThumbnails else { return }
        needsFilterThumbnails = false
        let base = settings.withFilter(.original)
        // 背景を変えているときは、写っている人や物の範囲も使う（範囲が見つかったら作り直す）
        let mask = base.background == .none ? nil : subjectMask
        if let key = filterThumbnailKey, key.settings == base, key.hasMask == (mask != nil) { return }
        isMakingFilterThumbnails = true
        let maxPixel = Self.thumbnailSourcePixels(crop: base.crop)
        let enhancement = currentAutoEnhancement   // 自動補正の分析結果は、フィルターによらず同じ
        Task { [weak self] in
            let thumbnails = await Task.detached(priority: .utility) { () -> [EditFilter: SendableImage] in
                guard let small = ViewerModel.scaled(source.cgImage, maxPixel: maxPixel) else { return [:] }
                var result: [EditFilter: SendableImage] = [:]
                for filter in EditFilter.allCases {
                    result[filter] = EditRenderer.render(small, base.withFilter(filter), mask: mask?.cgImage,
                                                         enhancement: enhancement).map(SendableImage.init)
                }
                return result
            }.value
            guard let self else { return }
            self.isMakingFilterThumbnails = false
            self.filterThumbnailKey = (base, mask != nil)
            self.filterThumbnails = thumbnails.mapValues(\.cgImage)
            if self.needsFilterThumbnails { self.makeFilterThumbnails() }
        }
    }

    /// 見本のもとにする画像の長い辺のピクセル数。
    /// 切り抜いたあとの見本が粗くならないよう、切り抜く範囲が小さいほど大きく縮める前の画像を使う
    private nonisolated static func thumbnailSourcePixels(crop: CGRect) -> Int {
        let longestCrop = max(crop.width, crop.height, 0.1)
        return Int(min(240 / longestCrop, CGFloat(previewPixelLength)))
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
        // マークアップの線も、画像と一緒に回す
        transformStrokes { EditRenderer.rotatedPoint($0, clockwiseTurns: delta) }
        resetCropToAspect()
    }

    func flipHorizontally() {
        settings.flipHorizontal.toggle()
        // 切り抜く範囲とマークアップの線も、画像と一緒に裏返す
        settings.crop.origin.x = 1 - settings.crop.maxX
        transformStrokes { CGPoint(x: 1 - $0.x, y: $0.y) }
    }

    func flipVertically() {
        settings.flipVertical.toggle()
        settings.crop.origin.y = 1 - settings.crop.maxY
        transformStrokes { CGPoint(x: $0.x, y: 1 - $0.y) }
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

    private func transformStrokes(_ transform: (CGPoint) -> CGPoint) {
        guard !settings.strokes.isEmpty else { return }
        settings.strokes = settings.strokes.map { stroke in
            var stroke = stroke
            stroke.points = stroke.points.map(transform)
            return stroke
        }
    }

    // MARK: マークアップ

    /// いまの道具と大きさでの線の太さ（長い辺に対する割合）
    var currentStrokeWidth: Double {
        markupTool == .highlighter ? markupSize * 0.005 : markupSize * 0.0015
    }

    /// 線を描く（ドラッグ中に呼ぶ）。消しゴムなら、その位置の線を消す
    /// - Parameter point: 切り抜く前の画像に対する割合
    func drawMarkup(at point: CGPoint) {
        if markupTool == .eraser {
            eraseStrokes(near: point)
            return
        }
        if currentStroke == nil {
            currentStroke = MarkupStroke(tool: markupTool, color: markupColor, width: currentStrokeWidth, points: [point])
        } else {
            currentStroke?.points.append(point)
        }
    }

    /// 描き終えた線を、編集の内容に加える
    func endMarkup() {
        guard let stroke = currentStroke else { return }
        currentStroke = nil
        settings.strokes.append(stroke)
    }

    /// 最後に描いた線を消す
    func undoStroke() {
        guard !settings.strokes.isEmpty else { return }
        settings.strokes.removeLast()
    }

    func clearMarkup() {
        settings.strokes = []
    }

    /// その位置に触れている線を消す
    private func eraseStrokes(near point: CGPoint) {
        // 縦と横の割合の違いをならして、長い辺を 1 とした距離で比べる
        let aspect = geometryAspect
        let sx: CGFloat = aspect >= 1 ? 1 : aspect
        let sy: CGFloat = aspect >= 1 ? 1 / aspect : 1
        let radius: CGFloat = 0.015
        let remaining = settings.strokes.filter { stroke in
            let reach = radius + CGFloat(stroke.width) / 2
            return !stroke.points.contains { p in
                hypot((p.x - point.x) * sx, (p.y - point.y) * sy) < reach
            }
        }
        if remaining.count != settings.strokes.count { settings.strokes = remaining }
    }

    // MARK: 背景

    func setBackground(_ mode: BackgroundMode) {
        // 同じ値なら何もしない。項目を選ぶボタン（ラジオボタン）は、表示するときに今の値を
        // 書き戻すことがあり、そのたびに設定を書き換えると、画面を描き直している最中の変更になる
        guard settings.background != mode else { return }
        settings.background = mode
        if mode != .none { detectSubjectIfNeeded() }
    }

    /// 背景の見本を用意する（「背景」のタブを表示したとき）。
    /// 見本には写っている人や物の範囲が要るので、まだ求めていなければ求めはじめる
    func prepareBackgroundThumbnails() {
        wantsBackgroundThumbnails = true
        guard source != nil else { return }
        detectSubjectIfNeeded()
        scheduleBackgroundThumbnails()
    }

    /// 背景の見本を、いまの編集の内容で作り直す。作っている途中なら、終わってから最新の内容でもう一度作る
    private func scheduleBackgroundThumbnails() {
        guard wantsBackgroundThumbnails else { return }
        needsBackgroundThumbnails = true
        guard !isMakingBackgroundThumbnails else { return }
        makeBackgroundThumbnails()
    }

    /// 背景の見本を作る。表示している画像と同じになるよう、いまの編集の内容
    /// （トリミング・回転・調整・フィルター・マークアップ・ぼかしの強さ・置き換える色）に、それぞれの背景の扱いを当てる。
    /// 範囲がまだないときや見つからなかったときは、「そのまま」だけを作る
    private func makeBackgroundThumbnails() {
        guard let source, needsBackgroundThumbnails else { return }
        needsBackgroundThumbnails = false
        let base = settings.withoutBackground
        let mask = subjectMask
        if let key = backgroundThumbnailKey, key.settings == base, key.hasMask == (mask != nil) { return }
        isMakingBackgroundThumbnails = true
        let maxPixel = Self.thumbnailSourcePixels(crop: base.crop)
        Task { [weak self] in
            let thumbnails = await Task.detached(priority: .utility) { () -> [BackgroundMode: SendableImage] in
                guard let small = ViewerModel.scaled(source.cgImage, maxPixel: maxPixel) else { return [:] }
                var result: [BackgroundMode: SendableImage] = [:]
                for mode in BackgroundMode.allCases where mode == .none || mask != nil {
                    var settings = base
                    settings.background = mode
                    result[mode] = EditRenderer.render(small, settings, mask: mask?.cgImage).map(SendableImage.init)
                }
                return result
            }.value
            guard let self else { return }
            self.isMakingBackgroundThumbnails = false
            self.backgroundThumbnailKey = (base, mask != nil)
            self.backgroundThumbnails = thumbnails.mapValues(\.cgImage)
            if self.needsBackgroundThumbnails { self.makeBackgroundThumbnails() }
        }
    }

    /// 写っている人や物の範囲を、まだ求めていなければ求める（時間がかかるので、背景を変えるときだけ）
    private func detectSubjectIfNeeded() {
        guard subjectState == .notStarted, let source else { return }
        subjectState = .detecting
        Task { [weak self] in
            let mask = await Task.detached(priority: .userInitiated) { () -> SendableImage? in
                SubjectMask.make(for: source.cgImage).map(SendableImage.init)
            }.value
            guard let self else { return }
            self.subjectMask = mask
            self.subjectState = mask == nil ? .notFound : .ready
            self.scheduleRender()
            self.scheduleFilterThumbnails()
            self.scheduleBackgroundThumbnails()
        }
    }

    /// いまの縦横の比（ピクセルでの「幅 ÷ 高さ」）。自由なら nil
    var currentCropRatio: CGFloat? {
        guard let ratio = settings.aspect.ratio(original: geometryAspect) else { return nil }
        return settings.portrait ? 1 / ratio : ratio
    }
}

private extension EditSettings {
    /// 背景の扱いだけを「そのまま」にしたもの（背景の見本のもとにする）
    var withoutBackground: EditSettings {
        var settings = self
        settings.background = .none
        return settings
    }

    /// フィルターだけを変えたもの（フィルターの見本に使う）
    func withFilter(_ filter: EditFilter) -> EditSettings {
        var settings = self
        settings.filter = filter
        return settings
    }
}
