import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// ズーム・パン・ダブルクリックリセットを担う画像表示ビュー
final class CanvasView: NSView {
    /// 表示する画像と、その更新日時。どちらかが変わったら読み直す（同じ名前で上書きされたときも）
    struct Source: Equatable {
        var url: URL?
        var modified: Date?
    }

    var source = Source() {
        didSet { if source != oldValue { loadImage() } }
    }
    private var url: URL? { source.url }

    private var image: NSImage? {
        didSet {
            if image !== oldValue {
                bitmapContents = nil
                vectorContents = nil
            }
        }
    }
    private var baseSize: CGSize = .zero

    /// フィット縮尺に対する倍率（1 = フィット表示 / 最小）
    private var zoomFactor: CGFloat = 1

    /// 画像を読み込み終えて、表示しているか
    var hasImage: Bool { image != nil }
    /// いまの縮尺（1 = 実寸）
    var displayScale: CGFloat { currentScale }
    /// ウィンドウに合わせた表示に対する倍率（1 = ウィンドウに合わせた表示）
    var zoomLevel: CGFloat { zoomFactor }
    /// 画像の中心の、表示領域の中心からのずれ（ポイント）
    var displayOffset: CGPoint { offset }

    /// 「ウィンドウに合わせて表示」の状態か（拡大していない・ズームのアニメーション中でもない）
    var isFittedToWindow: Bool {
        guard zoomTimer == nil, resetTimer == nil else { return false }
        return abs(zoomFactor - 1) < 1e-6
    }
    private var offset: CGPoint = .zero
    private var lastDragPoint: CGPoint = .zero
    nonisolated(unsafe) private var animationTimer: Timer?
    /// APNG・アニメーション WebP の、いま表示しているコマ（コマ送りしていなければ nil）
    private var animatedFrame: CGImage?
    /// 表示中の画像が、ImageIO でコマ送りする動く画像（APNG・アニメーション WebP）か
    private var isFrameAnimated = false
    /// コマ送りの番号。止めたり別の画像に切り替えたりしたら、前のコマ送りは次のコマで終わる
    private var frameAnimationGeneration = 0
    /// APNG・アニメーション WebP をコマ送りしているか
    private var isFrameAnimationRunning = false

    /// 動く画像（GIF・APNG・WebP）を再生しているか
    var isAnimating: Bool { animationTimer != nil || isFrameAnimationRunning }

    /// 動く画像の再生を止めておくか（編集画面の下に隠れている間など）。
    /// 解除すると、また再生を始める
    var isAnimationPaused = false {
        didSet {
            guard isAnimationPaused != oldValue else { return }
            if isAnimationPaused { stopAnimation() } else { startAnimationIfNeeded() }
        }
    }
    nonisolated(unsafe) private var resetTimer: Timer?
    nonisolated(unsafe) private var zoomTimer: Timer?
    private var targetZoom: CGFloat = 1
    private var targetOffset: CGPoint = .zero
    private var isPanning = false
    private var notifyOnNextLayout = false
    /// 読み込みの番号。裏で読んでいる間に別の画像へ切り替わったら、古い結果は捨てる
    private var loadGeneration = 0

    /// 表示上の回転（90° 単位・時計回りが正）。ファイルは変更しない
    var quarterTurns: Int = 0 {
        didSet { if quarterTurns != oldValue { applyRotation() } }
    }

    /// 現在の縮尺と、取りうる最小（フィット）・最大の縮尺が変わったときに呼ばれる（スライダー用）
    var onZoomStateChange: ((_ scale: CGFloat, _ minScale: CGFloat, _ maxScale: CGFloat) -> Void)?
    /// 最大の拡大率（4 = 400%）
    private let maxScale: CGFloat = 4
    /// 使う人がズームを操作したときに呼ばれる（ホイール・ピンチ・キー・スライダー・ダブルクリックなど）。
    /// 画像の切り替えやウィンドウの大きさの変化で縮尺が変わったときは呼ばれない（フルスクリーンの縮尺率の表示用）
    var onUserZoom: (() -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - レイヤー（GPU で描く）

    /// 画像を載せるレイヤー。拡大・縮小・移動・回転はレイヤーの大きさと位置と変形で行い、
    /// 実際に描くのは GPU に任せる（CPU で画像を描き直さないので、大きな画像でもなめらかに動く）
    private let imageLayer = CALayer()
    /// スライド中に押し出す、前の画像のレイヤー
    private let snapshotLayer = CALayer()
    /// スワイプ中に隣に見せる、前後の画像のレイヤー
    private let neighborLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUpLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpLayers()
    }

    private func setUpLayers() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay   // needsDisplay = true で updateLayer() が呼ばれる
        // 拡大した画像を、このビューの外に描かない。macOS 14 以降の NSView は、はみ出した部分も描くので、
        // 比較表示で隣の画像やすき間に重なってしまう
        clipsToBounds = true
        layer?.masksToBounds = true
        for sublayer in [snapshotLayer, neighborLayer, imageLayer] {
            sublayer.contentsGravity = .resize
            sublayer.minificationFilter = .trilinear   // 縮小はミップマップで、ちらつかずなめらかに
            sublayer.magnificationFilter = .linear
            sublayer.isHidden = true
            layer?.addSublayer(sublayer)
        }
    }

    override var wantsUpdateLayer: Bool { true }

    deinit {
        // タイマーは nonisolated(unsafe) にしてあるので、deinit（メインアクターの外）からも止められる
        animationTimer?.invalidate()
        resetTimer?.invalidate()
        zoomTimer?.invalidate()
    }

    // MARK: - 寸法

    /// 実寸（1 画像ピクセル = 1 ポイント）で表したサイズ。90°/270° 回転時は縦横が入れ替わる
    private var pointSize: CGSize {
        quarterTurns % 2 == 0 ? baseSize : CGSize(width: baseSize.height, height: baseSize.width)
    }

    private func applyRotation() {
        cancelZoomAnimation()
        zoomFactor = 1
        offset = .zero
        needsDisplay = true
        notifyScale()
    }

    /// スライドショー中は true。ズーム（ホイール・ピンチ・キー・スライダー・ダブルクリック）とパンを受け付けない。
    /// ロックするときに拡大していたら、ウィンドウに合わせた表示に戻す
    var zoomLocked = false {
        didSet {
            // スライドショーを始めた・止めたら、カーソル（手のひら・矢印）を決め直す
            defer { if zoomLocked != oldValue { refreshCursor() } }
            guard zoomLocked, !oldValue else { return }
            zoomLocked = false      // 戻す処理（resetZoom）自体はロックの前に行う
            resetZoom(byUser: false)
            zoomLocked = true
        }
    }

    /// 画面の上に重ねて表示しているもの（macOS 26 以降の、上のツールバー）の高さ。
    /// この分を除いた領域に画像を合わせるので、「ウィンドウに合わせる」で画像がツールバーの下に潜らない
    var topInset: CGFloat = 0 {
        didSet {
            guard topInset != oldValue else { return }
            insetsChanged()
        }
    }
    /// 画面の下に重ねて表示しているもの（サムネイル一覧・下部ツールバー）の高さ。
    /// この分を除いた領域に画像を合わせるので、「ウィンドウに合わせる」で画像がサムネイル一覧の下に潜らない
    var bottomInset: CGFloat = 0 {
        didSet {
            guard bottomInset != oldValue else { return }
            insetsChanged()
        }
    }
    /// 実際に使っている上下の余白。topInset・bottomInset に向かって滑らかに近づける
    private var displayedTopInset: CGFloat = 0
    private var displayedInset: CGFloat = 0
    private var insetTimer: Timer?

    /// 画像を表示する領域（上下の余白を除いた部分。isFlipped なので上が y = 0）
    private var imageArea: CGRect {
        CGRect(x: 0, y: displayedTopInset, width: bounds.width,
               height: max(0, bounds.height - displayedTopInset - displayedInset))
    }

    /// 余白が変わったとき。画面に出ていて画像があれば滑らかに、そうでなければすぐに変える
    /// （ウィンドウを開いた直後に、画像が動いて見えないように）
    private func insetsChanged() {
        guard window != nil, image != nil else {
            insetTimer?.invalidate()
            insetTimer = nil
            displayedTopInset = topInset
            displayedInset = bottomInset
            needsDisplay = true
            return
        }
        animateInset()
    }

    private func animateInset() {
        insetTimer?.invalidate()
        let startTop = displayedTopInset
        let endTop = topInset
        let start = displayedInset
        let end = bottomInset
        let duration: TimeInterval = 0.2
        let began = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
            let eased = t * t * (3 - 2 * t)   // 始めと終わりをゆっくりにする
            self.displayedTopInset = startTop + (endTop - startTop) * eased
            self.displayedInset = start + (end - start) * eased
            self.clampZoomToMaximum()
            self.clampOffset()
            self.needsDisplay = true
            if t >= 1 {
                timer.invalidate()
                self.insetTimer = nil
                self.notifyScale()   // ウィンドウに合わせた縮尺が変わったので、縮尺率の表示を更新する
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        insetTimer = timer
    }

    /// ウィンドウ（下の余白を除いた領域）に収まる縮尺。ただし実寸より大きくはしない
    private var fitScale: CGFloat {
        Self.fitScale(imageSize: pointSize, area: imageArea.size)
    }

    /// ウィンドウに合わせたときの縮尺（実寸より大きくはしない）
    nonisolated static func fitScale(imageSize size: CGSize, area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return 1 }
        return min(1, min(area.width / size.width, area.height / size.height))
    }

    private var currentScale: CGFloat { fitScale * zoomFactor }

    private var imageRect: CGRect {
        let s = currentScale
        let w = pointSize.width * s
        let h = pointSize.height * s
        let area = imageArea
        return CGRect(x: area.midX - w / 2 + offset.x,
                      y: area.midY - h / 2 + offset.y,
                      width: w, height: h)
    }

    // MARK: - 読み込み

    /// 画像を裏で読み込む。読み終わるまでは前の画像を表示しておく（スライドショーなどで黒い画面を挟まない）
    /// 表示中の画像を、画面に合う大きさまで縮小して読み込んだか（元の大きさは baseSize に入っている）
    private var isReducedImage = false
    /// 縮小して読み込んだ画像の長い辺のピクセル数
    private var loadedPixelLength: CGFloat = 0
    /// 元の大きさでの読み直しを始めたか（1 枚につき 1 回だけ）
    private var fullResolutionRequested = false
    /// 画像を表示し始めた読み込みの番号（RAW のプレビューを先に出したかどうかを見分ける）
    private var displayedGeneration = 0
    /// RAW に入っているプレビュー画像を、現像が終わるまでの間だけ表示しているか
    private var showingRawPreview = false

    /// 最初に読み込む大きさの上限（画面の長い辺のピクセル数）。
    /// 1 億画素を超えるような大きな画像でも、ふだんは画面に合う大きさだけメモリに展開する
    private var displayPixelLimit: Int {
        let screen = window?.screen ?? NSScreen.main
        let size = screen?.frame.size ?? CGSize(width: 2560, height: 1440)
        let scale = screen?.backingScaleFactor ?? 2
        return Int(max(size.width, size.height) * scale)
    }

    private func loadImage() {
        loadGeneration += 1
        let generation = loadGeneration
        guard let url else {
            apply(nil)
            return
        }
        let limit = displayPixelLimit
        let key = DecodedKey(url: url, modified: source.modified, limit: limit)
        // 先に読み込んであれば（前後の画像の先読み）、待たずにすぐ表示する
        if let cached = decodedCache[key] {
            apply(cached)
            prefetchNeighbors()
            return
        }
        // RAW は現像に時間がかかるので、中に入っているプレビュー画像（カメラが作った JPEG）を先に表示し、
        // 現像が終わったら差し替える
        if ViewerModel.rawExtensions.contains(url.pathExtension.lowercased()) {
            Task { [weak self] in
                let preview = await Task.detached(priority: .medium) {
                    CanvasView.decodeRawPreview(at: url, maxPixel: limit)
                }.value
                // 現像のほうが先に終わっていたら、プレビューは使わない
                guard let self, generation == self.loadGeneration,
                      self.displayedGeneration != generation, let preview else { return }
                self.displayedGeneration = generation
                self.apply(preview)
                self.showingRawPreview = true
            }
        }
        // ImageIO はデコードの途中で、内部の .default の処理を待つことがある。
        // こちらの優先度が高いと「優先度の逆転」になるので、同じ .medium（.default 相当）にそろえる
        Task { [weak self] in
            let decoded = await CanvasView.decodeInBackground(at: url, maxPixel: limit, priority: .medium)
            guard let self, generation == self.loadGeneration else { return }
            if let decoded { self.decodedCache[key] = decoded }   // 戻ってきたときもすぐ表示できるように
            if self.displayedGeneration == generation {
                // RAW のプレビューを表示中なら、縮尺や表示位置はそのままで、現像した画像に差し替える
                // （拡大して、元の大きさの画像がもう届いていたら差し替えない）
                if self.showingRawPreview, let decoded { self.replaceRawPreview(with: decoded) }
            } else {
                self.displayedGeneration = generation
                self.apply(decoded)
            }
            self.prefetchNeighbors()
        }
    }

    /// RAW のプレビュー画像を、現像した画像に差し替える（縮尺や表示位置は変えない）
    private func replaceRawPreview(with decoded: DecodedImage) {
        showingRawPreview = false
        image = decoded.image
        bitmapContents = decoded.cgImage
        isReducedImage = decoded.isReduced
        loadedPixelLength = decoded.loadedPixelLength
        needsDisplay = true
        // プレビューの表示中に拡大していたら、必要に応じて元の大きさで読み直す
        loadFullResolutionIfNeeded()
    }

    private func apply(_ decoded: DecodedImage?) {
        showingRawPreview = false
        isReducedImage = decoded?.isReduced ?? false
        loadedPixelLength = decoded?.loadedPixelLength ?? 0
        fullResolutionRequested = false
        stopAnimation()
        cancelResetAnimation()
        cancelZoomAnimation()
        zoomFactor = 1
        offset = .zero
        isFrameAnimated = decoded?.isAnimated ?? false
        image = decoded?.image
        bitmapContents = decoded?.cgImage   // ImageIO で読んだ画像は、そのままレイヤーに載せる
        baseSize = decoded?.size ?? .zero
        // 比較表示: 読み込みで拡大率と位置が元に戻ったことは、ほかの画像に伝えない。
        // ほかの画像が拡大されていれば、それに合わせる（読み込みに時間がかかった画像も、同じ見え方になるように）
        lastReportedView = (zoomFactor, .zero)
        if let state = syncedViewState?(), bounds.width > 0, bounds.height > 0 {
            applySyncedView(zoomFactor: state.zoomFactor, relativeOffset: state.relativeOffset)
        }
        startAnimationIfNeeded()
        resetSwipe()        // スワイプで動かしていた位置は、新しい画像では元に戻す
        startPendingSlide()
        needsDisplay = true
        refreshCursor()   // 画像が出た・消えたときに、手のひらと矢印を切り替える
        if image != nil {
            notifyScale()
        } else {
            // 読めなかったときは、縮尺率の表示を 100% に戻す（前の画像の値を残さない）
            onZoomStateChange?(1, 1, maxScale)
        }
    }

    /// 読み込んだ画像
    /// 読み込んだ画像。作ったあとは変えないので、スレッドをまたいで渡してよい（@unchecked Sendable）
    struct DecodedImage: @unchecked Sendable {
        let image: NSImage
        /// ImageIO で読んだ画像そのもの（レイヤーにそのまま載せる）。NSImage で読んだものは nil
        var cgImage: CGImage? = nil
        /// 元の画像の実寸（EXIF の向きを反映したピクセル数）。縮尺の計算はこの大きさで行う
        let size: CGSize
        /// 画面に合わせて縮小して読み込んだか
        let isReduced: Bool
        /// 実際に読み込んだ画像の長い辺のピクセル数
        let loadedPixelLength: CGFloat
        /// ImageIO でコマ送りする動く画像（APNG・アニメーション WebP）か。
        /// GIF は NSImage でコマ送りするので false
        var isAnimated = false
    }

    /// 画像を読み込み、表示に使う画像と実寸（ピクセル数）を返す
    ///
    /// 写真は ImageIO で EXIF の向きを反映した画像にしてから使う（縦向きの写真が引き伸ばされないように）。
    /// maxPixel を指定すると、元の画像がそれより大きいときは長い辺がその大きさになるよう縮小して読む。
    /// アニメーション GIF（コマ送りに NSBitmapImageRep が必要）、SVG（ImageIO で扱えない）、
    /// ICO・ICNS（複数サイズから最適なものを NSImage が選ぶ）は NSImage で読む（縮小しない）
    nonisolated static func decodeImage(at url: URL, maxPixel: Int? = nil) -> DecodedImage? {
        let ext = url.pathExtension.lowercased()
        if !ImageFormat.decodedWithNSImage.contains(ext),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
            // EXIF の向きを反映した（見た目どおりの）幅と高さが実寸
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            let oriented = ImageSize.oriented(width: w, height: h, orientation: orientation)
            let fullSize = CGSize(width: oriented.width, height: oriented.height)
            let fullLength = max(w, h)
            let length = min(fullLength, maxPixel ?? fullLength)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,   // 埋め込みの小さな画像ではなく元の画像から
                kCGImageSourceCreateThumbnailWithTransform: true,     // EXIF の向きを反映
                kCGImageSourceThumbnailMaxPixelSize: length,          // 元の大きさ、または画面に合う大きさ
                kCGImageSourceShouldCacheImmediately: true            // 描画時ではなく、ここ（裏）でデコードしておく
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let loaded = CGSize(width: cg.width, height: cg.height)
                let reduced = length < fullLength
                // EXIF で回す画像と、GPU で扱えないほど大きな画像は、コマ送りしない（最初のコマを表示する）
                let animated = orientation == 1 && fullLength <= maxTextureLength && hasAnimationFrames(source)
                return DecodedImage(image: NSImage(cgImage: cg, size: loaded),
                                    cgImage: cg,
                                    size: reduced ? fullSize : loaded,
                                    isReduced: reduced,
                                    loadedPixelLength: max(loaded.width, loaded.height),
                                    isAnimated: animated)
            }
        }
        guard let img = NSImage(contentsOf: url) else { return nil }
        // ピクセル数をそのまま実寸とする（ベクター画像などはポイントサイズ）
        let size = ImageSize.representationsSize(of: img).map { CGSize(width: $0.width, height: $0.height) } ?? img.size
        return DecodedImage(image: img, size: size, isReduced: false,
                            loadedPixelLength: max(size.width, size.height))
    }

    /// RAW に入っているプレビュー画像（カメラが作った JPEG）を読み込む。現像するより、ずっと速い。
    /// RAW でないとき、プレビューが小さすぎる（ぼやける）とき、縦横比が元の画像と違う（切り抜かれている）ときは nil。
    /// 実寸は元の RAW の大きさにし、縮小して読み込んだ扱いにする（拡大すると元の大きさで読み直す）
    nonisolated static func decodeRawPreview(at url: URL, maxPixel: Int) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              type.conforms(to: .rawImage),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let oriented = ImageSize.oriented(width: w, height: h,
                                          orientation: props[kCGImagePropertyOrientation] as? Int ?? 1)
        let fullSize = CGSize(width: oriented.width, height: oriented.height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,   // 入っているプレビューを使い、現像しない
            kCGImageSourceCreateThumbnailWithTransform: true,       // EXIF の向きを反映
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(w, h)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let loadedLength = max(cg.width, cg.height)
        // 一覧用の小さなサムネイルしか入っていないと、引き伸ばしてぼやけるので使わない
        guard loadedLength >= min(rawPreviewMinimumLength, maxPixel) else { return nil }
        // 縦横比が元の画像とほぼ同じか（カメラの設定で切り抜かれたプレビューだと、ゆがんで見える）
        let previewRatio = CGFloat(cg.width) / CGFloat(cg.height)
        let fullRatio = fullSize.width / fullSize.height
        guard abs(previewRatio / fullRatio - 1) < 0.02 else { return nil }
        return DecodedImage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)),
                            cgImage: cg,
                            size: fullSize,
                            isReduced: true,
                            loadedPixelLength: CGFloat(loadedLength))
    }

    /// RAW のプレビューとして使う画像の、長い辺の最小のピクセル数
    nonisolated static let rawPreviewMinimumLength = 1024

    /// 拡大して、縮小して読み込んだ画像では細かさが足りなくなったら、元の大きさで読み直す。
    /// 読み直している間は、縮小した画像を引き伸ばして表示しておく（縮尺や表示位置はそのまま）
    private func loadFullResolutionIfNeeded() {
        // 動く APNG・WebP は、ImageIO から届く元の大きさのコマを表示しているので、読み直さない
        guard isReducedImage, !isFrameAnimated, !fullResolutionRequested, let url, image != nil else { return }
        let backing = window?.backingScaleFactor ?? 2
        // 今の縮尺で画面に表示される、画像の長い辺の大きさ（画面のピクセル数）
        let shownLength = max(baseSize.width, baseSize.height) * currentScale * backing
        guard shownLength > loadedPixelLength * 1.05,
              loadedPixelLength < CGFloat(Self.maxTextureLength) else { return }
        fullResolutionRequested = true
        let generation = loadGeneration
        // ImageIO はデコードの途中で、内部の .default の処理を待つことがある。
        // こちらの優先度が高いと「優先度の逆転」になるので、同じ .medium（.default 相当）にそろえる
        Task { [weak self] in
            // GPU で扱える大きさ（長い辺 16384 ピクセル）までにする
            let decoded = await CanvasView.decodeInBackground(at: url, maxPixel: CanvasView.maxTextureLength,
                                                              priority: .medium)
            guard let self, generation == self.loadGeneration, let decoded else { return }
            self.showingRawPreview = false   // 元の大きさの画像が届いたら、あとから届く現像の結果では差し替えない
            self.image = decoded.image
            self.bitmapContents = decoded.cgImage
            self.isReducedImage = false
            self.loadedPixelLength = decoded.loadedPixelLength
            self.needsDisplay = true
        }
    }

    /// GPU で一度に扱える画像の大きさ（長い辺のピクセル数）
    nonisolated private static let maxTextureLength = 16384

    /// 画像を裏で読み込む（メインスレッドを止めないように）。
    /// ImageIO はデコードの途中で内部の .default の処理を待つことがあるので、優先度は .medium（.default 相当）以下にする
    nonisolated private static func decodeInBackground(at url: URL, maxPixel: Int?,
                                                       priority: TaskPriority) async -> DecodedImage? {
        await Task.detached(priority: priority) { decodeImage(at: url, maxPixel: maxPixel) }.value
    }

    /// 現在の縮尺と、その最小・最大値を通知（縮尺率の欄とスライダー用）
    private func notifyScale() {
        guard image != nil, bounds.width > 0, bounds.height > 0 else {
            notifyOnNextLayout = true   // まだレイアウト前なら、サイズが決まってから通知
            return
        }
        let fit = fitScale
        onZoomStateChange?(currentScale, fit, max(fit, maxScale))
        loadFullResolutionIfNeeded()
    }

    // MARK: - 動く画像（GIF・APNG・WebP）

    private func startAnimationIfNeeded() {
        stopAnimation()
        guard !isAnimationPaused else { return }
        // GIF は NSImage で読んでいるので、NSBitmapImageRep のコマを送る
        if let rep = image?.representations.first as? NSBitmapImageRep,
           let count = rep.value(forProperty: .frameCount) as? Int, count > 1 {
            scheduleNextFrame(rep, count: count)
            return
        }
        if isFrameAnimated { startFrameAnimation() }
    }

    /// 2 コマ以上あり、ImageIO でコマ送りする形式（APNG・アニメーション WebP）か。
    /// 拡張子が .gif でない GIF も、ImageIO で読むのでここでコマ送りする
    nonisolated static func hasAnimationFrames(_ source: CGImageSource) -> Bool {
        guard CGImageSourceGetCount(source) > 1, let type = CGImageSourceGetType(source) as String? else { return false }
        return [UTType.png, .webP, .gif].contains { $0.identifier == type }
    }

    /// APNG・アニメーション WebP のコマ送り。コマの重ね合わせと表示時間、くり返しの回数は、
    /// ImageIO（CGAnimateImageAtURLWithBlock）がファイルのとおりに扱い、コマはメインキューで届く
    private func startFrameAnimation() {
        guard let url else { return }
        frameAnimationGeneration += 1
        let generation = frameAnimationGeneration
        isFrameAnimationRunning = true
        let status = CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak self] _, frame, stop in
            let keepsGoing = MainActor.assumeIsolated { () -> Bool in
                // 止めた・別の画像に切り替えた・画面を閉じたあとのコマは使わず、コマ送りを終える
                guard let self, generation == self.frameAnimationGeneration else { return false }
                self.animatedFrame = frame
                self.needsDisplay = true
                return true
            }
            if !keepsGoing { stop.pointee = true }
        }
        if status != noErr {
            animatedFrame = nil
            isFrameAnimationRunning = false
        }
    }

    private func scheduleNextFrame(_ rep: NSBitmapImageRep, count: Int) {
        let duration = (rep.value(forProperty: .currentFrameDuration) as? Double) ?? 0.1
        let timer = makeMainTimer(interval: max(duration, 0.02), repeats: false) { [weak self] _ in
            guard let self else { return }
            let current = (rep.value(forProperty: .currentFrame) as? Int) ?? 0
            rep.setProperty(.currentFrame, withValue: (current + 1) % count)
            self.needsDisplay = true
            self.scheduleNextFrame(rep, count: count)
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        // APNG・WebP のコマ送りは、次のコマが届いたときに終わる。表示は最初のコマ（読み込んだ画像）に戻す
        frameAnimationGeneration += 1
        isFrameAnimationRunning = false
        if animatedFrame != nil {
            animatedFrame = nil
            needsDisplay = true
        }
    }

    // MARK: - ズーム・パン

    /// ズーム。animated が true のときは、目標値に向かって滑らかに近づける
    /// （連続して呼ばれた場合は目標値を積み重ね、現在の表示位置から追従する）
    func zoom(by factor: CGFloat, anchor: CGPoint? = nil, animated: Bool = true) {
        guard !zoomLocked, image != nil, pointSize.width > 0 else { return }
        onUserZoom?()   // それ以上拡大・縮小できないときも、縮尺率は表示する
        finishSlide()   // スライドの途中なら、終わった状態にしてからズームする
        cancelResetAnimation()
        let area = imageArea
        let anchor = anchor ?? CGPoint(x: area.midX, y: area.midY)
        let fit = fitScale
        let animating = zoomTimer != nil
        let baseZoom = animating ? targetZoom : zoomFactor
        let baseOffset = animating ? targetOffset : offset

        // 下限 = フィット（ウィンドウ or 実寸）、上限 = 絶対縮尺 maxScale
        let newZoom = min(max(baseZoom * factor, 1), max(1, maxScale / fit))
        let ratio = newZoom / baseZoom
        let center = CGPoint(x: area.midX + baseOffset.x, y: area.midY + baseOffset.y)
        let newCenter = CGPoint(x: anchor.x - (anchor.x - center.x) * ratio,
                                y: anchor.y - (anchor.y - center.y) * ratio)
        let newOffset = clamped(CGPoint(x: newCenter.x - area.midX, y: newCenter.y - area.midY),
                                scale: fit * newZoom)

        if animated {
            targetZoom = newZoom
            targetOffset = newOffset
            startZoomAnimation()
        } else {
            cancelZoomAnimation()
            zoomFactor = newZoom
            offset = newOffset
            needsDisplay = true
            notifyScale()
        }
    }

    /// ズームのアニメーションで、前のコマの時刻
    private var zoomAnimationLastTime: TimeInterval = 0

    private func startZoomAnimation() {
        guard zoomTimer == nil else { return }
        zoomAnimationLastTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - self.zoomAnimationLastTime, 0.05)
            self.zoomAnimationLastTime = now
            let k = CGFloat(1 - exp(-dt / 0.06))      // 時定数 60ms の指数的な追従
            // 倍率は対数空間で補間（拡大も縮小も速度感が揃う）
            self.zoomFactor = exp(log(self.zoomFactor) + (log(self.targetZoom) - log(self.zoomFactor)) * k)
            self.offset.x += (self.targetOffset.x - self.offset.x) * k
            self.offset.y += (self.targetOffset.y - self.offset.y) * k
            self.clampOffset()
            self.needsDisplay = true
            self.notifyScale()

            let done = abs(log(self.targetZoom / self.zoomFactor)) < 0.002
                && abs(self.targetOffset.x - self.offset.x) < 0.3
                && abs(self.targetOffset.y - self.offset.y) < 0.3
            if done {
                self.zoomFactor = self.targetZoom
                self.offset = self.targetOffset
                self.cancelZoomAnimation()
                self.needsDisplay = true
                self.notifyScale()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        zoomTimer = timer
    }

    /// 進行中のズームアニメーションをその場で止める
    private func cancelZoomAnimation() {
        zoomTimer?.invalidate()
        zoomTimer = nil
    }

    /// 実寸（1:1 = 100%）で表示。現在の表示中心を保つ
    func actualSize() {
        guard image != nil else { return }
        let baseZoom = zoomTimer != nil ? targetZoom : zoomFactor
        let scale = fitScale * baseZoom
        guard scale > 0 else { return }
        zoom(by: 1 / scale)
    }

    /// 縮尺を直接指定する（スライダー用）。表示の中心を保ち、アニメーションはしない
    func setScale(_ scale: CGFloat) {
        guard image != nil else { return }
        let base = fitScale * (zoomTimer != nil ? targetZoom : zoomFactor)
        guard base > 0, scale > 0 else { return }
        zoom(by: scale / base, animated: false)
    }

    /// フィット表示へリセット（既定ではアニメーション付き）
    /// - Parameter byUser: 使う人の操作か（スライドショーを始めるときなど、アプリが戻すときは false）
    func resetZoom(animated: Bool = true, byUser: Bool = true) {
        guard !zoomLocked else { return }
        if byUser { onUserZoom?() }
        finishSlide()
        cancelResetAnimation()
        cancelZoomAnimation()
        let startZoom = zoomFactor
        let startOffset = offset
        guard startZoom != 1 || startOffset != .zero else { return }

        guard animated else {
            zoomFactor = 1
            offset = .zero
            needsDisplay = true
            notifyScale()
            return
        }

        let duration: TimeInterval = 0.25
        let startTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - startTime) / duration)
            let eased = 1 - pow(1 - progress, 3)                       // ease-out
            // 倍率は対数空間で補間すると拡大縮小の速度が均一に見える
            self.zoomFactor = exp(log(startZoom) * (1 - eased))
            self.offset = CGPoint(x: startOffset.x * (1 - eased), y: startOffset.y * (1 - eased))
            self.needsDisplay = true
            self.notifyScale()
            if progress >= 1 {
                self.zoomFactor = 1
                self.offset = .zero
                self.cancelResetAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    private func cancelResetAnimation() {
        resetTimer?.invalidate()
        resetTimer = nil
    }

    // MARK: - カーソル

    // 画像を表示している間は常に手のひらカーソル

    /// カーソルを決めるための追跡領域
    ///
    /// 以前は cursor rect（resetCursorRects）で手のひらにしていたが、画像の上に重ねた SwiftUI のボタン
    /// （前後へのボタン）などの上を通ると矢印に戻され、画像の上に戻っても手のひらにならないことがあった。
    /// cursor rect は「その範囲に入ったとき」にしか効かないため。そこで、ポインターが動くたびに決め直す
    private var cursorTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateCursor(at: event.locationInWindow)
    }

    /// いまのポインターの位置で、カーソルを決め直す（画像が変わったときや、ドラッグを終えたとき）
    private func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        updateCursor(at: window.mouseLocationOutsideOfEventStream)
    }

    /// ポインターが画像の領域（ほかのボタンなどが重なっていないところ）にあれば、カーソルを決める。
    /// 画像があれば手のひら、なければ（スライドショー中も）矢印。ボタンの上などでは何もしない
    private func updateCursor(at locationInWindow: NSPoint) {
        guard !isPanning, isDirectlyUnderPointer(locationInWindow) else { return }
        if image != nil, !zoomLocked {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// その位置で一番上にあるのがこのビュー（またはその中）か。上に SwiftUI のボタンなどが重なっていれば false
    private func isDirectlyUnderPointer(_ locationInWindow: NSPoint) -> Bool {
        guard let contentView = window?.contentView else { return false }
        let point = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        var view = contentView.hitTest(point)
        while let current = view {
            if current === self { return true }
            view = current.superview
        }
        return false
    }

    /// キーボード用のパン。ビュー座標での移動量（正の dx は画像が右へ、正の dy は画像が下へ動く）
    func pan(dx: CGFloat, dy: CGFloat) {
        guard !zoomLocked, image != nil else { return }
        finishSlide()
        cancelResetAnimation()
        cancelZoomAnimation()
        offset.x += dx
        offset.y += dy
        clampOffset()
        needsDisplay = true
    }

    /// ウィンドウを広げるとフィット縮尺が大きくなり、同じ倍率でも縮尺が上限（400%）を超えるので抑える
    private func clampZoomToMaximum() {
        let fit = fitScale
        guard fit > 0 else { return }
        let limit = max(1, maxScale / fit)
        if zoomFactor > limit { zoomFactor = limit }
        if targetZoom > limit { targetZoom = limit }
    }

    /// 指定した縮尺でのオフセットを、ウィンドウ境界内に収めた値で返す
    private func clamped(_ o: CGPoint, scale s: CGFloat) -> CGPoint {
        let area = imageArea
        let maxX = max(0, (pointSize.width * s - area.width) / 2)
        let maxY = max(0, (pointSize.height * s - area.height) / 2)
        return CGPoint(x: min(max(o.x, -maxX), maxX), y: min(max(o.y, -maxY), maxY))
    }

    /// パンはウィンドウ境界まで（画像の端がウィンドウの内側に入らない）
    private func clampOffset() {
        let s = currentScale
        let area = imageArea
        let maxX = max(0, (pointSize.width * s - area.width) / 2)
        let maxY = max(0, (pointSize.height * s - area.height) / 2)
        offset.x = min(max(offset.x, -maxX), maxX)
        offset.y = min(max(offset.y, -maxY), maxY)
    }

    // MARK: - 描画（レイヤーの配置）

    /// ビットマップの画像を、レイヤーに載せる形（CGImage）にしたもの
    private var bitmapContents: CGImage?
    /// SVG などのベクター画像を、表示する大きさで描いたもの（大きさが変わったら描き直す）
    private var vectorContents: (image: CGImage, pixelSize: CGSize)?

    /// ベクター画像か（SVG・PDF。拡大したときに、その大きさで描き直してくっきり見せる）
    private var isVectorImage: Bool {
        guard let image else { return false }
        return image.representations.contains {
            $0 is NSPDFImageRep || String(describing: type(of: $0)).contains("SVG")
        }
    }

    /// レイヤーに載せる画像（表示する大きさ pixelSize に合わせる。ビットマップは大きさにかかわらず同じもの）
    private func layerContents(pixelSize: CGSize) -> CGImage? {
        guard let image else { return nil }
        // APNG・アニメーション WebP は、ImageIO から届いたいまのコマを載せる
        if let animatedFrame { return animatedFrame }
        // アニメーション GIF は、いまのコマを載せる
        if animationTimer != nil, let rep = image.representations.first as? NSBitmapImageRep {
            return rep.cgImage
        }
        if let bitmapContents { return bitmapContents }
        if isVectorImage {
            let longest = CGFloat(Self.maxTextureLength)
            var size = CGSize(width: max(1, pixelSize.width.rounded()), height: max(1, pixelSize.height.rounded()))
            if max(size.width, size.height) > longest {
                let ratio = longest / max(size.width, size.height)
                size = CGSize(width: (size.width * ratio).rounded(), height: (size.height * ratio).rounded())
            }
            if let cached = vectorContents, cached.pixelSize == size { return cached.image }
            var rect = CGRect(origin: .zero, size: size)
            guard let rendered = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            vectorContents = (rendered, size)
            return rendered
        }
        // ICO・ICNS などは、一番大きな画像を選んでもらう
        var rect = CGRect(origin: .zero, size: baseSize)
        bitmapContents = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        return bitmapContents
    }

    /// レイヤーの y 軸が、ビューと同じく下向きか（回転の向きを合わせるため）
    private var isLayerGeometryFlipped: Bool {
        convertToLayer(CGPoint(x: 0, y: 1)).y > convertToLayer(CGPoint.zero).y
    }

    /// 画像を、ビューの座標で rect（回転したあとの外枠）に、quarterTurns だけ時計回りに回して置く
    private func place(_ target: CALayer, contents: CGImage?, in rect: CGRect, quarterTurns turns: Int) {
        let turns = ((turns % 4) + 4) % 4
        let unrotated = turns % 2 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width)
        target.contents = contents
        target.bounds = CGRect(origin: .zero, size: unrotated)
        target.position = convertToLayer(CGPoint(x: rect.midX, y: rect.midY))
        let degrees = CGFloat(turns) * 90 * (isLayerGeometryFlipped ? 1 : -1)
        target.setAffineTransform(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        target.isHidden = contents == nil
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)   // レイヤーの暗黙のアニメーションを止める（動きはこちらで付ける）
        defer { CATransaction.commit() }

        var background = NSColor.windowBackgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor.windowBackgroundColor.cgColor
        }
        layer?.backgroundColor = background

        let width = bounds.width
        var imageShift: CGFloat = 0
        imageLayer.opacity = 1
        snapshotLayer.opacity = 1
        if let snapshot = slideSnapshot {
            snapshotLayer.contents = snapshot.contents
            snapshotLayer.bounds = snapshot.bounds
            snapshotLayer.position = snapshot.position
            snapshotLayer.setAffineTransform(snapshot.transform)
            snapshotLayer.magnificationFilter = snapshot.magnification
            snapshotLayer.isHidden = snapshot.contents == nil
            let progress = slideEasedProgress
            if slideStyle == .crossfade {
                // クロスフェード中: 前の画像をその場で薄くしながら、新しい画像を濃くする
                snapshotLayer.opacity = Float(1 - progress)
                imageLayer.opacity = Float(progress)
            } else {
                // スライド中: 前の画像を押し出しながら、新しい画像を反対側から入れる
                let moved = width * progress * slideDirection
                // 横に動かす量を、レイヤーの座標に直す（x 軸の向きはビューと同じ）
                snapshotLayer.position.x -= moved
                imageShift = width * slideDirection - moved
            }
        } else if !snapshotLayer.isHidden {
            snapshotLayer.isHidden = true
            snapshotLayer.contents = nil
        }

        // スワイプ中: いまの画像を指に付けて動かし、空いた側に前後の画像を見せる
        if slideSnapshot == nil, swipeOffset != 0 {
            imageShift = swipeOffset
            placeNeighborLayer()
        } else if !neighborLayer.isHidden {
            neighborLayer.isHidden = true
            neighborLayer.contents = nil
        }

        placeImageLayer(shift: imageShift)
        reportViewChangeIfNeeded()
    }

    /// 表示中の画像のレイヤーを、いまの縮尺・位置・向きで置く（shift だけ横にずらす）
    private func placeImageLayer(shift: CGFloat) {
        guard image != nil, pointSize.width > 0 else {
            imageLayer.isHidden = true
            imageLayer.contents = nil
            return
        }
        let rect = imageRect.offsetBy(dx: shift, dy: 0)
        let backing = window?.backingScaleFactor ?? 2
        let unrotated = CGSize(width: baseSize.width * currentScale, height: baseSize.height * currentScale)
        let contents = layerContents(pixelSize: CGSize(width: unrotated.width * backing,
                                                       height: unrotated.height * backing))
        // 400% を超えるような大きな拡大では、ピクセルの境目をくっきり見せる
        imageLayer.magnificationFilter = currentScale > 4 ? .nearest : .linear
        place(imageLayer, contents: contents, in: rect, quarterTurns: quarterTurns)
    }

    /// いまの画像のレイヤーの姿（スライドで押し出す前の画像として使う）。shift だけ横にずらした位置
    private func imageLayerSnapshot() -> LayerSnapshot? {
        guard image != nil, pointSize.width > 0 else { return nil }
        let saved = (imageLayer.contents, imageLayer.bounds, imageLayer.position,
                     imageLayer.affineTransform(), imageLayer.magnificationFilter, imageLayer.isHidden)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeImageLayer(shift: 0)
        let snapshot = LayerSnapshot(contents: imageLayer.contents, bounds: imageLayer.bounds,
                                     position: imageLayer.position, transform: imageLayer.affineTransform(),
                                     magnification: imageLayer.magnificationFilter)
        // 画面の表示は、次の updateLayer() まで変えない
        imageLayer.contents = saved.0
        imageLayer.bounds = saved.1
        imageLayer.position = saved.2
        imageLayer.setAffineTransform(saved.3)
        imageLayer.magnificationFilter = saved.4
        imageLayer.isHidden = saved.5
        CATransaction.commit()
        return snapshot
    }

    /// レイヤーの姿を写したもの（スライドで押し出す前の画像）
    private struct LayerSnapshot {
        let contents: Any?
        let bounds: CGRect
        let position: CGPoint
        let transform: CGAffineTransform
        let magnification: CALayerContentsFilter
    }

    // MARK: - トラックパッドのスワイプで前後の画像へ

    /// スワイプで移れる前後の画像（1 = 次、-1 = 前）。ないとき・移れないとき（スライドショー中）は nil
    var swipeNeighbor: ((Int) -> (url: URL, modified: Date?, quarterTurns: Int)?)?
    /// スワイプで前後の画像へ移ることが決まったときに呼ぶ（1 = 次へ、-1 = 前へ）。移れたら true
    var onSwipeCommit: ((Int) -> Bool)?

    /// 画面の左右の向き。右から左に書く言語（アラビア語など）では -1 で、「次」の画像が左側になる
    private var layoutSign: Int {
        userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    }

    /// 2本指の動き1回分を、拡大・縮小とスワイプのどちらとして扱うか
    private enum ScrollGestureMode { case undecided, zoom, swipe }
    private var scrollGestureMode: ScrollGestureMode = .zoom
    /// どちらとして扱うか決めるまでの動きの合計
    private var gestureTravel = CGSize.zero
    /// スワイプで画像を横に動かしている量（ポイント。右へ動かすと正）
    private var swipeOffset: CGFloat = 0
    /// スワイプの最近の速さ（ポイント/秒。右へ動かすと正）
    private var swipeVelocity: CGFloat = 0
    private var lastSwipeTime: TimeInterval = 0
    /// スワイプのあと、指を離してから続く慣性のスクロールを無視する（拡大・縮小にしない）
    private var ignoresMomentum = false
    /// スワイプをやめて、元の位置へ戻しているアニメーション
    private var swipeSettleTimer: Timer?

    /// スワイプ中に、隣に見せる前後の画像（サムネイル）
    private struct NeighborPreview {
        let url: URL
        let image: CGImage
        /// 元の画像の大きさ（ピクセル）。ウィンドウに合わせた大きさを、本物の画像と同じにするため
        let size: CGSize
        /// Arnuo の中で右に回した回数（その画像を回して見ていたら、同じ向きで見せる）
        let quarterTurns: Int
    }
    private var neighborPreviews: [Int: NeighborPreview] = [:]

    /// トラックパッドのスワイプで前後の画像へ移れるか（比較表示の画像では false）
    var allowsSwipe = true

    /// スワイプを始めてよいか（設定でスライドを選んでいて、画像がウィンドウに合っているとき）
    private var canSwipe: Bool {
        allowsSwipe && TransitionStyle.current == .slide
            && image != nil && !zoomLocked && isFittedToWindow && slideSnapshot == nil
            && bounds.width > 0
    }

    /// トラックパッドの横の動きならスワイプとして扱い、true を返す。縦の動きやマウスのホイールは false（拡大・縮小）
    private func handleSwipe(_ event: NSEvent) -> Bool {
        // 指を離したあとの慣性のスクロール
        if !event.momentumPhase.isEmpty {
            guard ignoresMomentum else { return false }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                ignoresMomentum = false
            }
            return true
        }
        // マウスのホイールなど、指の動きの始まりと終わりがわからないもの
        guard !event.phase.isEmpty, event.hasPreciseScrollingDeltas else { return false }

        if event.phase.contains(.began) {
            ignoresMomentum = false
            gestureTravel = .zero
            scrollGestureMode = canSwipe ? .undecided : .zoom
        }
        let ending = event.phase.contains(.ended) || event.phase.contains(.cancelled)

        switch scrollGestureMode {
        case .zoom:
            return false
        case .undecided:
            // 少し動くまで待って、横の動きならスワイプ、縦の動きなら拡大・縮小にする
            gestureTravel.width += event.scrollingDeltaX
            gestureTravel.height += event.scrollingDeltaY
            if ending {
                scrollGestureMode = .zoom
                return true
            }
            guard hypot(gestureTravel.width, gestureTravel.height) >= 6 else { return true }
            if abs(gestureTravel.width) > abs(gestureTravel.height) * 1.2 {
                scrollGestureMode = .swipe
                beginSwipe(at: event.timestamp)
                moveSwipe(by: fingerDistance(gestureTravel.width, event), at: event.timestamp)
                return true
            }
            scrollGestureMode = .zoom
            return false
        case .swipe:
            if ending {
                endSwipe(cancelled: event.phase.contains(.cancelled))
            } else {
                moveSwipe(by: fingerDistance(event.scrollingDeltaX, event), at: event.timestamp)
            }
            return true
        }
    }

    /// スクロールの量を、指の動いた向きの量にする（右へ動かすと正）。
    /// 「ナチュラルなスクロール」の設定にかかわらず、画像は指に付いて動く
    private func fingerDistance(_ delta: CGFloat, _ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? delta : -delta
    }

    private func beginSwipe(at time: TimeInterval) {
        swipeSettleTimer?.invalidate()
        swipeSettleTimer = nil
        swipeVelocity = 0
        lastSwipeTime = time
        loadNeighborPreviews()
    }

    private func moveSwipe(by distance: CGFloat, at time: TimeInterval) {
        // 隣の画像がない側（最初・最後の画像）へは、動きを小さくして引っぱっている感じにする
        // （右へ動かすと左側の画像が見える。左側が「前」か「次」かは、言語の書く向きで変わる）
        let towardsDirection = ((swipeOffset + distance) > 0 ? -1 : 1) * layoutSign
        let resistance: CGFloat = swipeNeighbor?(towardsDirection) == nil ? 0.3 : 1
        swipeOffset += distance * resistance
        let dt = time - lastSwipeTime
        if dt > 0 {
            // 速さは、なめらかにするため直前の値と混ぜる
            swipeVelocity = swipeVelocity * 0.5 + (distance / CGFloat(dt)) * 0.5
        }
        lastSwipeTime = time
        needsDisplay = true
    }

    /// 指を離したとき。半分以上動かしたか、勢いよく払ったら前後の画像へ移り、そうでなければ元に戻す
    private func endSwipe(cancelled: Bool) {
        scrollGestureMode = .zoom
        ignoresMomentum = true
        let width = bounds.width
        // 左へ動かしたら右側の画像（ふつうは次、右から左に書く言語では前）へ移る
        let direction = (swipeOffset < 0 ? 1 : -1) * layoutSign
        let farEnough = abs(swipeOffset) > width * 0.5
        let flicked = abs(swipeVelocity) > 600 && (swipeVelocity < 0) == (swipeOffset < 0)
            && abs(swipeOffset) > 20
        // いまの画像を、動かす前の位置で写し取る（スライドの続きで、これを押し出す）
        guard !cancelled, swipeOffset != 0, swipeNeighbor?(direction) != nil, farEnough || flicked,
              let snapshot = imageLayerSnapshot() else {
            settleSwipeBack()
            return
        }
        let offset = swipeOffset
        pendingSlide = PendingSlide(snapshot: snapshot, direction: CGFloat(direction),
                                    requestedAt: ProcessInfo.processInfo.systemUptime,
                                    startProgress: min(abs(offset) / width, 1), fromSwipe: true)
        // 次の画像が読み込まれるまでは、指を離した位置のまま待つ（読み込めたら、そこからスライドで続ける）
        if onSwipeCommit?(direction) != true {
            pendingSlide = nil
            settleSwipeBack()
        }
    }

    /// スワイプをやめて、画像を元の位置へ戻す
    /// スワイプを戻すアニメーションで、前のコマの時刻
    private var swipeSettleLastTime: TimeInterval = 0

    private func settleSwipeBack() {
        swipeSettleTimer?.invalidate()
        swipeSettleLastTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - self.swipeSettleLastTime, 0.05)
            self.swipeSettleLastTime = now
            self.swipeOffset *= CGFloat(exp(-dt / 0.06))   // 時定数 60ms で元の位置へ
            if abs(self.swipeOffset) < 0.5 {
                self.resetSwipe()
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        swipeSettleTimer = timer
    }

    /// スワイプで動かした位置を、すぐ元に戻す
    private func resetSwipe() {
        swipeSettleTimer?.invalidate()
        swipeSettleTimer = nil
        guard swipeOffset != 0 else { return }
        swipeOffset = 0
        needsDisplay = true
    }

    /// スワイプ中に隣に見せる前後の画像のレイヤーを置く（いまの画像と同じく、ウィンドウに合わせた大きさ）
    private func placeNeighborLayer() {
        let side = swipeOffset < 0 ? 1 : -1   // 見せる側（1 = 右側、-1 = 左側）
        guard let preview = neighborPreviews[side * layoutSign] else {
            neighborLayer.isHidden = true
            return
        }
        let area = imageArea
        let turns = ((preview.quarterTurns % 4) + 4) % 4
        // 回して見ている画像は、回したあとの幅と高さで合わせる
        let size = turns % 2 == 0 ? preview.size : CGSize(width: preview.size.height, height: preview.size.width)
        guard size.width > 0, size.height > 0 else { return }
        // 本物の画像と同じく、ウィンドウに合わせる（元の大きさより大きくはしない）
        let scale = min(1, min(area.width / size.width, area.height / size.height))
        let w = size.width * scale, h = size.height * scale
        let shift = swipeOffset + CGFloat(side) * bounds.width
        let rect = CGRect(x: area.midX - w / 2 + shift, y: area.midY - h / 2, width: w, height: h)
        neighborLayer.magnificationFilter = .linear
        place(neighborLayer, contents: preview.image, in: rect, quarterTurns: turns)
    }

    /// 前後の画像のサムネイルを用意する（サムネイル一覧と同じキャッシュを使う）
    private func loadNeighborPreviews() {
        for direction in [-1, 1] {
            guard let neighbor = swipeNeighbor?(direction) else {
                neighborPreviews[direction] = nil
                continue
            }
            if let preview = neighborPreviews[direction],
               preview.url == neighbor.url, preview.quarterTurns == neighbor.quarterTurns { continue }
            neighborPreviews[direction] = nil
            // 先読みしてあれば、その画像を使う（サムネイルより細かい）
            if let decoded = decodedCache.first(where: { $0.key.url == neighbor.url
                                                         && $0.key.modified == neighbor.modified })?.value,
               let cg = decoded.processingImage {
                neighborPreviews[direction] = NeighborPreview(url: neighbor.url, image: cg, size: decoded.size,
                                                              quarterTurns: neighbor.quarterTurns)
                continue
            }
            Task { @MainActor [weak self] in
                let image = await Thumbnailer.thumbnail(for: neighbor.url, modified: neighbor.modified)
                guard let self, let image,
                      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      self.swipeNeighbor?(direction)?.url == neighbor.url,
                      self.neighborPreviews[direction] == nil else { return }
                let size = Self.pixelSize(of: neighbor.url) ?? image.size
                self.neighborPreviews[direction] = NeighborPreview(url: neighbor.url, image: cg, size: size,
                                                                   quarterTurns: neighbor.quarterTurns)
                if self.swipeOffset != 0 { self.needsDisplay = true }
            }
        }
    }

    /// 画像の大きさ（ピクセル。EXIF の向きを反映）。ファイルの先頭の情報だけを読むので速い
    private static func pixelSize(of url: URL) -> CGSize? {
        ImageSize.propertiesSize(of: url).map { CGSize(width: $0.width, height: $0.height) }
    }

    // MARK: - 比較表示（ズームの連動）

    /// 拡大率か表示位置が変わったときに呼ばれる（比較表示で、ほかの画像も同じように動かすため）。
    /// 位置は、画像の中心がどれだけずれているかを、表示している画像の大きさに対する割合で渡す
    /// （大きさの違う画像どうしでも、同じあたりを表示できるように）
    var onViewChange: ((_ zoomFactor: CGFloat, _ relativeOffset: CGPoint) -> Void)?
    /// 画像を読み込んだときに合わせる、ほかの画像の拡大率と位置（比較表示用）
    var syncedViewState: (() -> (zoomFactor: CGFloat, relativeOffset: CGPoint)?)?
    /// 最後に知らせた（または、ほかの画像に合わせた）拡大率と位置。同じ値を何度も知らせないように使う
    private var lastReportedView: (zoomFactor: CGFloat, relativeOffset: CGPoint)?

    /// 表示位置を、表示している画像の大きさに対する割合で表したもの
    private var relativeOffset: CGPoint {
        Self.relativeOffset(offset, imageSize: pointSize, scale: currentScale)
    }

    /// ほかの画像の拡大率と位置（割合）を、この画像に当てはめたときの拡大率と表示位置。
    /// 拡大できる限度を超えないようにし、画像の端より外は見せない
    /// - Parameters:
    ///   - imageSize: この画像の大きさ（ポイント）
    ///   - area: 画像を表示する領域の大きさ
    ///   - maxScale: 拡大できる最大の縮尺（実寸に対して）
    nonisolated static func syncedView(zoomFactor: CGFloat, relativeOffset: CGPoint, imageSize: CGSize,
                                       area: CGSize, maxScale: CGFloat) -> (zoomFactor: CGFloat, offset: CGPoint) {
        let fit = fitScale(imageSize: imageSize, area: area)
        let zoom = min(max(zoomFactor, 1), max(1, maxScale / fit))
        let scale = fit * zoom
        let maxX = max(0, (imageSize.width * scale - area.width) / 2)
        let maxY = max(0, (imageSize.height * scale - area.height) / 2)
        let x = relativeOffset.x * imageSize.width * scale
        let y = relativeOffset.y * imageSize.height * scale
        return (zoom, CGPoint(x: min(max(x, -maxX), maxX), y: min(max(y, -maxY), maxY)))
    }

    /// 表示位置を、表示している画像の大きさに対する割合にする（syncedView の逆）
    nonisolated static func relativeOffset(_ offset: CGPoint, imageSize: CGSize, scale: CGFloat) -> CGPoint {
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        guard w > 0, h > 0 else { return .zero }
        return CGPoint(x: offset.x / w, y: offset.y / h)
    }

    /// 拡大率か表示位置が、最後に知らせたときから変わっていれば知らせる（描画のたびに呼ぶ）
    private func reportViewChangeIfNeeded() {
        guard let onViewChange, image != nil else { return }
        let relative = relativeOffset
        if let last = lastReportedView, last.zoomFactor == zoomFactor, last.relativeOffset == relative { return }
        lastReportedView = (zoomFactor, relative)
        onViewChange(zoomFactor, relative)
    }

    /// ほかの画像と同じ拡大率と位置にする（比較表示）。この画像で行える範囲に収め、アニメーションはしない
    func applySyncedView(zoomFactor newZoom: CGFloat, relativeOffset relative: CGPoint) {
        guard image != nil, pointSize.width > 0, pointSize.height > 0 else { return }
        cancelResetAnimation()
        cancelZoomAnimation()
        let synced = Self.syncedView(zoomFactor: newZoom, relativeOffset: relative,
                                     imageSize: pointSize, area: imageArea.size, maxScale: maxScale)
        zoomFactor = synced.zoomFactor
        offset = synced.offset
        targetZoom = zoomFactor
        targetOffset = offset
        // 合わせた結果は、ほかの画像に知らせ返さない（行き来して動きが止まらなくなるのを防ぐ）
        lastReportedView = (zoomFactor, relativeOffset)
        needsDisplay = true
        notifyScale()   // 拡大したら、細かい画像を読み直す
    }

    // MARK: - 前後の画像の先読み

    /// 先読みする前後の画像（次・前。スライドショー中は、次に表示する画像も）。モデルが答える
    var prefetchCandidates: (() -> [(url: URL, modified: Date?)])?

    /// 読み込んだ画像を見分けるもの（画像・更新日時・読み込んだ大きさの上限）
    private struct DecodedKey: Hashable {
        let url: URL
        let modified: Date?
        let limit: Int
    }
    /// 読み込んだ画像（表示中の画像と、その前後）。前後へ移ったときに、待たずに表示する
    private var decodedCache: [DecodedKey: DecodedImage] = [:]
    /// 先読みしている途中の画像
    private var prefetching: Set<DecodedKey> = []

    /// 表示中の画像の前後を裏で読み込んでおく。表示中と前後以外の画像は手放す（メモリを使いすぎないように）
    private func prefetchNeighbors() {
        let limit = displayPixelLimit
        var wanted: Set<DecodedKey> = []
        if let url { wanted.insert(DecodedKey(url: url, modified: source.modified, limit: limit)) }
        let neighbors = (prefetchCandidates?() ?? []).map {
            DecodedKey(url: $0.url, modified: $0.modified, limit: limit)
        }
        wanted.formUnion(neighbors)
        decodedCache = decodedCache.filter { wanted.contains($0.key) }
        for key in neighbors where decodedCache[key] == nil && !prefetching.contains(key) {
            prefetching.insert(key)
            // 表示中の画像の読み込みより後回しにする（優先度は低め。ImageIO の内部の処理を待っても逆転しない）
            Task { [weak self] in
                let decoded = await CanvasView.decodeInBackground(at: key.url, maxPixel: key.limit,
                                                                  priority: .utility)
                guard let self else { return }
                self.prefetching.remove(key)
                // 読み終わるまでに別の画像へ移っていて、もう前後でなければ手放す
                let stillWanted = (self.prefetchCandidates?() ?? []).contains {
                    $0.url == key.url && $0.modified == key.modified
                }
                if stillWanted, let decoded { self.decodedCache[key] = decoded }
            }
        }
    }

    // MARK: - 前後の画像へのスライド

    /// スライドにかける時間（秒）
    nonisolated fileprivate static let slideDuration: TimeInterval = 0.25
    /// いまの切り替えにかける時間（秒）。スライドショーでは長めにする
    private var currentSlideDuration: TimeInterval = CanvasView.slideDuration
    /// 次の画像の読み込みにこれより長くかかったら、スライドせずにそのまま切り替える（秒）。
    /// 大きな画像で、待たされたあとに遅れてスライドするのを避ける
    private static let slideMaxWait: TimeInterval = 0.5

    /// 次の画像が読み込まれたら始めるスライド
    private struct PendingSlide {
        let snapshot: LayerSnapshot
        let direction: CGFloat
        let requestedAt: TimeInterval
        /// スライドをどこから始めるか（0〜1）。スワイプで途中まで動かしていたら、その続きから
        var startProgress: CGFloat = 0
        /// スワイプで決めたものか（読み込みに時間がかかっても、スライドで続ける）
        var fromSwipe = false
        /// スライドかクロスフェードか
        var style: TransitionStyle = .slide
        /// かける時間（秒）
        var duration: TimeInterval = CanvasView.slideDuration
    }
    private var pendingSlide: PendingSlide?
    /// スライド中の、前の画像を写し取ったもの（スライドしていないときは nil）
    private var slideSnapshot: LayerSnapshot?
    /// 1 = 次へ（左へ押し出す）、-1 = 前へ（右へ押し出す）
    private var slideDirection: CGFloat = 1
    /// いまの切り替えのアニメーション（スライドかクロスフェード）
    private var slideStyle: TransitionStyle = .slide
    private var slideStartedAt: TimeInterval = 0
    private var slideStartProgress: CGFloat = 0
    private var slideTimer: Timer?

    /// スライドの進み具合（0〜1）。終わりに向かってゆっくりになる
    private var slideEasedProgress: CGFloat {
        let t = min(max((ProcessInfo.processInfo.systemUptime - slideStartedAt) / currentSlideDuration, 0), 1)
        return slideStartProgress + (1 - slideStartProgress) * CGFloat(1 - pow(1 - t, 3))
    }

    /// 前後の画像へ移る直前に呼ぶ。いまの表示を写し取っておき、次の画像が読み込まれたらスライドさせる
    /// - Parameters:
    ///   - direction: 1 = 次へ、-1 = 前へ
    ///   - style: 設定にかかわらず使うアニメーション（スライドショーのクロスフェードなど）。nil なら設定のもの
    ///   - duration: かける時間（秒）。nil ならふつうの長さ
    func prepareSlide(direction: Int, style forcedStyle: TransitionStyle? = nil, duration: TimeInterval? = nil) {
        finishSlide()   // 前のスライドの途中なら、終わった状態にしてから写し取る
        resetSwipe()    // スワイプを戻している途中なら、元の位置にしてから写し取る
        pendingSlide = nil
        // 設定で「なし」を選んでいるときは、アニメーションしない（最初の状態はクロスフェード）
        var style = forcedStyle ?? TransitionStyle.current
        guard style != .none, image != nil, bounds.width > 0, bounds.height > 0,
              let snapshot = imageLayerSnapshot() else { return }
        // 「視差効果を減らす」がオンのときは、横に動くスライドの代わりに、動きのないクロスフェードにする
        if style == .slide, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            style = .crossfade
        }
        pendingSlide = PendingSlide(snapshot: snapshot, direction: direction < 0 ? -1 : 1,
                                    requestedAt: ProcessInfo.processInfo.systemUptime, style: style,
                                    duration: duration ?? Self.slideDuration)
    }

    /// 切り替えのアニメーションを、その場で終わらせる（キーを押し続けて次々に送るとき）
    func cancelTransition() {
        pendingSlide = nil
        finishSlide()
        resetSwipe()
    }

    /// 次の画像が読み込まれたときに、用意しておいたスライドを始める
    private func startPendingSlide() {
        guard let pending = pendingSlide else { return }
        pendingSlide = nil
        guard image != nil,
              pending.fromSwipe
                || ProcessInfo.processInfo.systemUptime - pending.requestedAt <= Self.slideMaxWait else { return }
        slideSnapshot = pending.snapshot
        // 画面上で動かす向き。右から左に書く言語では、「次」の画像は左から入ってくる
        slideDirection = pending.direction * CGFloat(layoutSign)
        slideStartProgress = pending.startProgress
        slideStyle = pending.style
        currentSlideDuration = pending.duration
        slideStartedAt = ProcessInfo.processInfo.systemUptime
        slideTimer?.invalidate()
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.needsDisplay = true
            if ProcessInfo.processInfo.systemUptime - self.slideStartedAt >= self.currentSlideDuration {
                self.finishSlide()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    /// スライドをその場で終わらせる（新しい画像だけを表示する）
    private func finishSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        guard slideSnapshot != nil else { return }
        slideSnapshot = nil
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        clampZoomToMaximum()
        clampOffset()
        needsDisplay = true
        // ウィンドウのリサイズ（と、レイアウト確定前に保留した通知）で縮尺を通知
        if image != nil, newSize.width > 0, newSize.height > 0,
           newSize != oldSize || notifyOnNextLayout {
            notifyOnNextLayout = false
            notifyScale()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true   // 背景色（ダーク・ライト）を塗り直す
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        clampOffset()
        vectorContents = nil  // 画面の解像度が変わったら、SVG などを描き直す
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimation()
            cancelResetAnimation()
            cancelZoomAnimation()
            endPanning()
        } else {
            startAnimationIfNeeded()
        }
    }

    // MARK: - 入力

    override func scrollWheel(with event: NSEvent) {
        if handleSwipe(event) { return }
        zoomByScroll(event)
    }

    /// ホイール・トラックパッドの縦の動きで拡大・縮小する
    private func zoomByScroll(_ event: NSEvent) {
        let delta: CGFloat
        let k: CGFloat
        if event.hasPreciseScrollingDeltas {
            delta = event.scrollingDeltaY
            k = 0.01
        } else {
            delta = event.deltaY
            k = 0.1
        }
        guard delta != 0 else { return }
        // トラックパッドの連続スクロールは即時に反映し、刻みのあるホイールは滑らかに動かす
        zoom(by: exp(delta * k), anchor: convert(event.locationInWindow, from: nil),
             animated: !event.hasPreciseScrollingDeltas)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, anchor: convert(event.locationInWindow, from: nil), animated: false)
    }

    override func mouseDown(with event: NSEvent) {
        guard !zoomLocked else { return }
        finishSlide()
        if event.clickCount == 2 {
            resetZoom()
            return
        }
        cancelResetAnimation()
        cancelZoomAnimation()
        lastDragPoint = convert(event.locationInWindow, from: nil)
        // パン中は握った手のカーソル
        if image != nil, !isPanning {
            NSCursor.closedHand.set()
            isPanning = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        endPanning()
    }

    private func endPanning() {
        guard isPanning else { return }
        isPanning = false
        refreshCursor()   // 手のひらに戻す（ポインターがボタンの上などに移っていれば、そのまま）
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        offset.x += p.x - lastDragPoint.x
        offset.y += p.y - lastDragPoint.y
        lastDragPoint = p
        clampOffset()
        needsDisplay = true
    }
}

struct ImageCanvas: NSViewRepresentable {
    let url: URL?
    /// ファイルの更新日時。上書きされたら読み直す
    let modified: Date?
    let rotation: Int
    /// 画面の上に重ねて表示しているもの（macOS 26 以降の、上のツールバー）の高さ
    var topInset: CGFloat = 0
    /// 画面の下に重ねて表示しているもの（サムネイル一覧・下部ツールバー）の高さ
    var bottomInset: CGFloat = 0
    /// スライドショー中は true（ズームとパンを受け付けない）。
    /// SwiftUI は、この構造体の値が変わったときだけ updateNSView を呼ぶので、
    /// model から読むのではなく、値として受け取る（スライドショーを止めたときに確実に解除するため）
    var zoomLocked: Bool = false
    /// 動く画像の再生を止めておくか（編集画面の下に隠れている間）
    var pausesAnimation: Bool = false
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.onZoomStateChange = { [weak model] scale, minScale, maxScale in
            model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
        }
        view.swipeNeighbor = { [weak model] direction in model?.neighborForSwipe(direction) }
        view.prefetchCandidates = { [weak model] in model?.prefetchCandidates() ?? [] }
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
        view.onSwipeCommit = { [weak model] direction in model?.swipe(direction) ?? false }
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        view.topInset = topInset
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked
        view.isAnimationPaused = pausesAnimation
        model.canvas = view
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        view.topInset = topInset
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked   // スライドショー中はズームできない
        view.isAnimationPaused = pausesAnimation
        model.canvas = view
    }
}

/// メインスレッドの RunLoop で動くタイマーを作る（追加はそれぞれの呼び出し側で行う）。
/// Timer のブロックは、どのスレッドで呼ばれるか型の上ではわからないので、Swift 6 ではメインアクターの
/// 値に触れない。メインの RunLoop に追加したタイマーはメインスレッドで動くので、
/// MainActor.assumeIsolated で「メインアクターの上で動いている」と示してから中の処理を呼ぶ
@MainActor
func makeMainTimer(interval: TimeInterval, repeats: Bool,
                   _ body: @escaping @MainActor (Timer) -> Void) -> Timer {
    // Swift 6 では、メインアクターの関数（body）はそのまま Timer のブロック（@Sendable）に持ち込める
    Timer(timeInterval: interval, repeats: repeats) { timer in
        nonisolated(unsafe) let timer = timer
        MainActor.assumeIsolated { body(timer) }
    }
}
