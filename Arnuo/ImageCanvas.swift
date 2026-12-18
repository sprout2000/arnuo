import SwiftUI

/// A wrapper to use CanvasView in SwiftUI
struct ImageCanvas: NSViewRepresentable {
    let url: URL?
    /// The file's modification date. Reload the image when it's overwritten
    let modified: Date?
    /// The file identifier. When only the name changes, the image is kept as it is (not reloaded)
    var identity: UInt64? = nil
    let rotation: Int
    /// The height of what is overlaid at the top (the top toolbar on macOS 26 and later)
    var topInset: CGFloat = 0
    /// The height of what is overlaid at the bottom (the thumbnail strip and the bottom toolbar)
    var bottomInset: CGFloat = 0
    /// true during a slideshow (zooming and panning are ignored).
    /// SwiftUI calls updateNSView only when this struct's values change, so this is passed as a value
    /// rather than read from the model (so it's reliably cleared when the slideshow stops)
    var zoomLocked: Bool = false
    /// Whether to pause animated images (while hidden under the editor)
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
        view.onImageShown = { [weak model] in model?.slideshowImageDidAppear() }
        view.listedIdentity = { [weak model] url in model?.fileIdentifiers[url] }
        view.show(.init(url: url, modified: modified, identity: identity), quarterTurns: rotation)
        view.topInset = topInset
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked
        view.isAnimationPaused = pausesAnimation
        model.canvas = view
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.show(.init(url: url, modified: modified, identity: identity), quarterTurns: rotation)
        view.topInset = topInset
        view.bottomInset = bottomInset
        view.zoomLocked = zoomLocked   // No zooming during a slideshow
        view.isAnimationPaused = pausesAnimation
        model.canvas = view
    }
}
