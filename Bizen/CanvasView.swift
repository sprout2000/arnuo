import AppKit
import ImageIO
import SwiftUI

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

    private var image: NSImage?
    private var baseSize: CGSize = .zero

    /// フィット縮尺に対する倍率（1 = フィット表示 / 最小）
    private var zoomFactor: CGFloat = 1

    /// 「ウィンドウに合わせて表示」の状態か（拡大していない・ズームのアニメーション中でもない）
    var isFittedToWindow: Bool {
        guard zoomTimer == nil, resetTimer == nil else { return false }
        return abs(zoomFactor - 1) < 1e-6
    }
    private var offset: CGPoint = .zero
    private var lastDragPoint: CGPoint = .zero
    private var animationTimer: Timer?
    private var resetTimer: Timer?
    private var zoomTimer: Timer?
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
    /// 画像を右クリック（control＋クリック）したときに開くメニューを作る
    var contextMenuProvider: (() -> NSMenu?)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit {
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
        window?.invalidateCursorRects(for: self)
        notifyScale()
    }

    /// スライドショー中は true。ズーム（ホイール・ピンチ・キー・スライダー・ダブルクリック）とパンを受け付けない。
    /// ロックするときに拡大していたら、ウィンドウに合わせた表示に戻す
    var zoomLocked = false {
        didSet {
            guard zoomLocked, !oldValue else { return }
            zoomLocked = false      // 戻す処理（resetZoom）自体はロックの前に行う
            resetZoom()
            zoomLocked = true
        }
    }

    /// 画面の下に重ねて表示しているもの（フルスクリーンのサムネイルバー）の高さ。
    /// この分を除いた領域に画像を合わせるので、「ウィンドウに合わせる」で画像がサムネイルバーの下に潜らない
    var bottomInset: CGFloat = 0 {
        didSet {
            guard bottomInset != oldValue else { return }
            animateInset()
        }
    }
    /// 実際に使っている下の余白。bottomInset に向かって滑らかに近づける
    private var displayedInset: CGFloat = 0
    private var insetTimer: Timer?

    /// 画像を表示する領域（下の余白を除いた部分。isFlipped なので上が y = 0）
    private var imageArea: CGRect {
        CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - displayedInset))
    }

    private func animateInset() {
        insetTimer?.invalidate()
        let start = displayedInset
        let end = bottomInset
        let duration: TimeInterval = 0.2
        let began = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
            let eased = t * t * (3 - 2 * t)   // 始めと終わりをゆっくりにする
            self.displayedInset = start + (end - start) * eased
            self.clampZoomToMaximum()
            self.clampOffset()
            self.needsDisplay = true
            if t >= 1 {
                timer.invalidate()
                self.insetTimer = nil
                self.window?.invalidateCursorRects(for: self)
                self.notifyScale()   // ウィンドウに合わせた縮尺が変わったので、縮尺率の表示を更新する
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        insetTimer = timer
    }

    /// ウィンドウ（下の余白を除いた領域）に収まる縮尺。ただし実寸より大きくはしない
    private var fitScale: CGFloat {
        let size = pointSize
        let area = imageArea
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
        // ImageIO はデコードの途中で、内部の .default の処理を待つことがある。
        // こちらの優先度が高いと「優先度の逆転」になるので、同じ .default にそろえる。
        // メインスレッドから頼むと、何も指定しなければメインスレッドの高い優先度が引き継がれてしまうので、
        // .enforceQoS で .default に固定する
        DispatchQueue.global(qos: .default).async(qos: .default, flags: .enforceQoS) { [weak self] in
            let decoded = CanvasView.decodeImage(at: url, maxPixel: limit)
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration else { return }
                self.apply(decoded)
            }
        }
    }

    private func apply(_ decoded: DecodedImage?) {
        isReducedImage = decoded?.isReduced ?? false
        loadedPixelLength = decoded?.loadedPixelLength ?? 0
        fullResolutionRequested = false
        stopAnimation()
        cancelResetAnimation()
        cancelZoomAnimation()
        zoomFactor = 1
        offset = .zero
        image = decoded?.image
        baseSize = decoded?.size ?? .zero
        startAnimationIfNeeded()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if image != nil {
            notifyScale()
        } else {
            // 読めなかったときは、縮尺率の表示を 100% に戻す（前の画像の値を残さない）
            onZoomStateChange?(1, 1, maxScale)
        }
    }

    /// 読み込んだ画像
    struct DecodedImage {
        let image: NSImage
        /// 元の画像の実寸（EXIF の向きを反映したピクセル数）。縮尺の計算はこの大きさで行う
        let size: CGSize
        /// 画面に合わせて縮小して読み込んだか
        let isReduced: Bool
        /// 実際に読み込んだ画像の長い辺のピクセル数
        let loadedPixelLength: CGFloat
    }

    /// 画像を読み込み、表示に使う画像と実寸（ピクセル数）を返す
    ///
    /// 写真は ImageIO で EXIF の向きを反映した画像にしてから使う（縦向きの写真が引き伸ばされないように）。
    /// maxPixel を指定すると、元の画像がそれより大きいときは長い辺がその大きさになるよう縮小して読む。
    /// アニメーション GIF（コマ送りに NSBitmapImageRep が必要）、SVG（ImageIO で扱えない）、
    /// ICO・ICNS（複数サイズから最適なものを NSImage が選ぶ）は NSImage で読む（縮小しない）
    static func decodeImage(at url: URL, maxPixel: Int? = nil) -> DecodedImage? {
        let ext = url.pathExtension.lowercased()
        if !["gif", "svg", "ico", "icns"].contains(ext),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
            // EXIF の向きが 90° 回転（5〜8）なら、見た目どおりに幅と高さを入れ替えたものが実寸
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            let fullSize = (5...8).contains(orientation)
                ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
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
                return DecodedImage(image: NSImage(cgImage: cg, size: loaded),
                                    size: reduced ? fullSize : loaded,
                                    isReduced: reduced,
                                    loadedPixelLength: max(loaded.width, loaded.height))
            }
        }
        guard let img = NSImage(contentsOf: url) else { return nil }
        var w = 0, h = 0
        for rep in img.representations {
            w = max(w, rep.pixelsWide)
            h = max(h, rep.pixelsHigh)
        }
        // ピクセル数をそのまま実寸とする（ベクター画像などはポイントサイズ）
        let size = (w > 0 && h > 0) ? CGSize(width: w, height: h) : img.size
        return DecodedImage(image: img, size: size, isReduced: false,
                            loadedPixelLength: max(size.width, size.height))
    }

    /// 拡大して、縮小して読み込んだ画像では細かさが足りなくなったら、元の大きさで読み直す。
    /// 読み直している間は、縮小した画像を引き伸ばして表示しておく（縮尺や表示位置はそのまま）
    private func loadFullResolutionIfNeeded() {
        guard isReducedImage, !fullResolutionRequested, let url, image != nil else { return }
        let backing = window?.backingScaleFactor ?? 2
        // 今の縮尺で画面に表示される、画像の長い辺の大きさ（画面のピクセル数）
        let shownLength = max(baseSize.width, baseSize.height) * currentScale * backing
        guard shownLength > loadedPixelLength * 1.05 else { return }
        fullResolutionRequested = true
        let generation = loadGeneration
        // ImageIO はデコードの途中で、内部の .default の処理を待つことがある。
        // こちらの優先度が高いと「優先度の逆転」になるので、同じ .default にそろえる。
        // メインスレッドから頼むと、何も指定しなければメインスレッドの高い優先度が引き継がれてしまうので、
        // .enforceQoS で .default に固定する
        DispatchQueue.global(qos: .default).async(qos: .default, flags: .enforceQoS) { [weak self] in
            let decoded = CanvasView.decodeImage(at: url)
            DispatchQueue.main.async {
                guard let self, generation == self.loadGeneration, let decoded else { return }
                self.image = decoded.image
                self.isReducedImage = false
                self.loadedPixelLength = decoded.loadedPixelLength
                self.needsDisplay = true
            }
        }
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

    // MARK: - アニメーション GIF

    private func startAnimationIfNeeded() {
        stopAnimation()
        guard let rep = image?.representations.first as? NSBitmapImageRep,
              let count = rep.value(forProperty: .frameCount) as? Int, count > 1 else { return }
        scheduleNextFrame(rep, count: count)
    }

    private func scheduleNextFrame(_ rep: NSBitmapImageRep, count: Int) {
        let duration = (rep.value(forProperty: .currentFrameDuration) as? Double) ?? 0.1
        let timer = Timer(timeInterval: max(duration, 0.02), repeats: false) { [weak self] _ in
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
    }

    // MARK: - ズーム・パン

    /// ズーム。animated が true のときは、目標値に向かって滑らかに近づける
    /// （連続して呼ばれた場合は目標値を積み重ね、現在の表示位置から追従する）
    func zoom(by factor: CGFloat, anchor: CGPoint? = nil, animated: Bool = true) {
        guard !zoomLocked, image != nil, pointSize.width > 0 else { return }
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
            window?.invalidateCursorRects(for: self)
            notifyScale()
        }
    }

    private func startZoomAnimation() {
        guard zoomTimer == nil else { return }
        var last = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - last, 0.05)
            last = now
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
                self.window?.invalidateCursorRects(for: self)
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
    func resetZoom(animated: Bool = true) {
        guard !zoomLocked else { return }
        cancelResetAnimation()
        cancelZoomAnimation()
        let startZoom = zoomFactor
        let startOffset = offset
        guard startZoom != 1 || startOffset != .zero else { return }

        guard animated else {
            zoomFactor = 1
            offset = .zero
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            notifyScale()
            return
        }

        let duration: TimeInterval = 0.25
        let startTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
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
                self.window?.invalidateCursorRects(for: self)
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

    /// 画像を表示している間は常に手のひらカーソル
    override func resetCursorRects() {
        super.resetCursorRects()
        if image != nil { addCursorRect(bounds, cursor: .openHand) }
    }

    /// キーボード用のパン。ビュー座標での移動量（正の dx は画像が右へ、正の dy は画像が下へ動く）
    func pan(dx: CGFloat, dy: CGFloat) {
        guard !zoomLocked, image != nil else { return }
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

    // MARK: - 描画

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard let image else { return }
        let rect = imageRect
        guard rect.intersects(dirtyRect) else { return }
        NSGraphicsContext.current?.imageInterpolation = currentScale > 4 ? .none : .high
        // 表示矩形の中心を原点に回転してから描く（フリップ座標系では正の角度が時計回り）
        let s = currentScale
        let w = baseSize.width * s
        let h = baseSize.height * s
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: rect.midX, yBy: rect.midY)
        transform.rotate(byDegrees: CGFloat(quarterTurns) * 90)
        transform.concat()
        image.draw(in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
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
        window?.invalidateCursorRects(for: self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true   // 背景色（動的カラー）を再描画
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        clampOffset()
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

    /// 右クリックで開くメニュー。表示している画像の上でだけ開く（まわりの余白では開かない）
    override func menu(for event: NSEvent) -> NSMenu? {
        guard image != nil, imageRect.contains(convert(event.locationInWindow, from: nil)) else { return nil }
        return contextMenuProvider?()
    }

    override func mouseDown(with event: NSEvent) {
        // control＋クリックは右クリックと同じ（パンやダブルクリックの拡大はしない）
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        guard !zoomLocked else { return }
        if event.clickCount == 2 {
            resetZoom()
            return
        }
        cancelResetAnimation()
        cancelZoomAnimation()
        lastDragPoint = convert(event.locationInWindow, from: nil)
        // パン中は握った手のカーソル
        if image != nil, !isPanning {
            NSCursor.closedHand.push()
            isPanning = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        endPanning()
    }

    private func endPanning() {
        guard isPanning else { return }
        NSCursor.pop()
        isPanning = false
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
    /// 画面の下に重ねて表示しているもの（フルスクリーンのサムネイルバー）の高さ
    var bottomInset: CGFloat = 0
    /// スライドショー中は true（ズームとパンを受け付けない）。
    /// SwiftUI は、この構造体の値が変わったときだけ updateNSView を呼ぶので、
    /// model から読むのではなく、値として受け取る（スライドショーを止めたときに確実に解除するため）
    var zoomLocked: Bool = false
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.onZoomStateChange = { [weak model] scale, minScale, maxScale in
            model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
        }
        view.contextMenuProvider = { [weak model] in model?.makeImageContextMenu() }
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked
        model.canvas = view
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked   // スライドショー中はズームできない
        model.canvas = view
    }
}
