import SwiftUI

/// CanvasView を SwiftUI で使うためのラッパー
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
