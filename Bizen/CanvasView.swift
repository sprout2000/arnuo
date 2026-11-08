import AppKit
import SwiftUI

/// ズーム・パン・ダブルクリックリセットを担う画像表示ビュー
final class CanvasView: NSView {
    var url: URL? {
        didSet { if url != oldValue { loadImage() } }
    }

    private var image: NSImage?
    private var baseSize: CGSize = .zero

    /// フィット縮尺に対する倍率（1 = フィット表示 / 最小）
    private var zoomFactor: CGFloat = 1
    private var offset: CGPoint = .zero
    private var lastDragPoint: CGPoint = .zero
    private var animationTimer: Timer?
    private var resetTimer: Timer?
    private var isPanning = false
    private var notifyOnNextLayout = false

    /// 縮尺（%・小数点以下切り捨て）が変わったときに呼ばれる
    var onScaleChange: ((Int) -> Void)?
    private let maxScale: CGFloat = 16

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit {
        animationTimer?.invalidate()
        resetTimer?.invalidate()
    }

    // MARK: - 寸法

    /// 実寸（1 画像ピクセル = 1 ポイント）で表したサイズ
    private var pointSize: CGSize { baseSize }

    /// ウィンドウに収まる縮尺。ただし実寸より大きくはしない
    private var fitScale: CGFloat {
        let size = pointSize
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        return min(1, min(bounds.width / size.width, bounds.height / size.height))
    }

    private var currentScale: CGFloat { fitScale * zoomFactor }

    private var imageRect: CGRect {
        let s = currentScale
        let w = pointSize.width * s
        let h = pointSize.height * s
        return CGRect(x: bounds.midX - w / 2 + offset.x,
                      y: bounds.midY - h / 2 + offset.y,
                      width: w, height: h)
    }

    // MARK: - 読み込み

    private func loadImage() {
        stopAnimation()
        cancelResetAnimation()
        zoomFactor = 1
        offset = .zero
        window?.invalidateCursorRects(for: self)
        guard let url, let img = NSImage(contentsOf: url) else {
            image = nil
            baseSize = .zero
            needsDisplay = true
            return
        }
        image = img
        var w = 0, h = 0
        for rep in img.representations {
            w = max(w, rep.pixelsWide)
            h = max(h, rep.pixelsHigh)
        }
        // ピクセル数をそのまま実寸とする（ベクター画像などはポイントサイズ）
        baseSize = (w > 0 && h > 0) ? CGSize(width: w, height: h) : img.size
        startAnimationIfNeeded()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        notifyScale()
    }

    /// 現在の縮尺を % で通知（小数点以下切り捨て。1e-6 は浮動小数点誤差の補正）
    private func notifyScale() {
        guard image != nil, bounds.width > 0, bounds.height > 0 else {
            notifyOnNextLayout = true   // まだレイアウト前なら、サイズが決まってから通知
            return
        }
        onScaleChange?(Int(floor(currentScale * 100 + 1e-6)))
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

    func zoom(by factor: CGFloat, anchor: CGPoint? = nil) {
        guard image != nil, pointSize.width > 0 else { return }
        cancelResetAnimation()
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let fit = fitScale
        let oldScale = currentScale
        // 下限 = フィット（ウィンドウ or 実寸）、上限 = 絶対縮尺 maxScale
        let newZoom = min(max(zoomFactor * factor, 1), max(1, maxScale / fit))
        let ratio = (fit * newZoom) / oldScale

        let center = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
        let newCenter = CGPoint(x: anchor.x - (anchor.x - center.x) * ratio,
                                y: anchor.y - (anchor.y - center.y) * ratio)
        zoomFactor = newZoom
        offset = CGPoint(x: newCenter.x - bounds.midX, y: newCenter.y - bounds.midY)
        clampOffset()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        notifyScale()
    }

    /// フィット表示へリセット（既定ではアニメーション付き）
    func resetZoom(animated: Bool = true) {
        cancelResetAnimation()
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
        guard image != nil else { return }
        cancelResetAnimation()
        offset.x += dx
        offset.y += dy
        clampOffset()
        needsDisplay = true
    }

    /// パンはウィンドウ境界まで（画像の端がウィンドウの内側に入らない）
    private func clampOffset() {
        let s = currentScale
        let maxX = max(0, (pointSize.width * s - bounds.width) / 2)
        let maxY = max(0, (pointSize.height * s - bounds.height) / 2)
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
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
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
        zoom(by: exp(delta * k), anchor: convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, anchor: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            resetZoom()
            return
        }
        cancelResetAnimation()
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
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.onScaleChange = { [weak model] percent in model?.showScale(percent) }
        view.url = url
        model.canvas = view
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.url = url
        model.canvas = view
    }
}
