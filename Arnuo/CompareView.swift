import AppKit
import SwiftUI

// MARK: - Compare view

/// Shows the images checked in the thumbnail strip (2 to 4) side by side.
/// Zooming or panning one of them moves the others the same way
struct CompareView: View {
    @ObservedObject var model: ViewerModel
    @StateObject private var sync = CompareZoomSync()

    var body: some View {
        let urls = model.compareURLs
        // Identify the images by an ID that stays the same when one is renamed or overwritten,
        // so its view (and the zoom and position) is kept
        let ids = urls.map { model.compareIDs[$0].map(AnyHashable.init) ?? AnyHashable($0) }
        VStack(spacing: Self.spacing) {
            // Rows by position and images by ID, so adding or removing an image keeps the others' views
            // (identifying a row by its images would make every pane, and load every image, again)
            let rows = Self.rows(of: urls)
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: Self.spacing) {
                    ForEach(rows[index].map { ComparedImage(url: $0, id: model.compareIDs[$0].map(AnyHashable.init) ?? AnyHashable($0)) }) { image in
                        let url = image.url
                        ComparePane(url: url,
                                    modified: model.modificationDates[url],
                                    identity: model.fileIdentifiers[url],
                                    rotation: model.rotation(of: url),
                                    // Breaks ties when choosing the image the toolbar and keys zoom (leftmost first)
                                    order: urls.firstIndex(of: url) ?? 0,
                                    sync: sync,
                                    model: model)
                    }
                }
            }
        }
        .padding(Self.spacing)
        // When the compared images change, fit them all to the window again (to align how they look).
        // Not when one is only renamed or overwritten, even if renaming changes the order
        .onChange(of: Set(ids)) { sync.resetAll() }
    }

    /// A compared image and its ID
    private struct ComparedImage: Identifiable {
        let url: URL
        let id: AnyHashable
    }

    /// The space between the images and around them. Shows the images as large as possible
    /// while keeping a gap wide enough to see the boundary between similar images
    static let spacing: CGFloat = 4

    /// The layout: 2 × 2 for four images, otherwise one row
    static func rows(of urls: [URL]) -> [[URL]] {
        let columns = urls.count == 4 ? 2 : max(urls.count, 1)
        return stride(from: 0, to: urls.count, by: columns).map {
            Array(urls[$0..<min($0 + columns, urls.count)])
        }
    }
}

/// Keeps the zoom level and position the same across the compared images
@MainActor
final class CompareZoomSync: ObservableObject {
    /// The views of the compared images (closed ones drop out automatically)
    private let views = NSHashTable<CanvasView>.weakObjects()
    /// The current zoom level and position (to align images that finish loading later)
    private(set) var state: (zoomFactor: CGFloat, relativeOffset: CGPoint)?
    /// The model whose canvas (the target of the keys and the bottom toolbar's zoom controls) and zoom level are set
    weak var model: ViewerModel?
    /// Each image's position among the compared images and its last reported zoom limits
    private var panes: [ObjectIdentifier: (view: WeakCanvas, order: Int, minScale: CGFloat?, maxScale: CGFloat?)] = [:]
    /// The image the keys and the bottom toolbar zoom, and whose zoom level the toolbar shows
    private weak var primary: CanvasView?

    /// A weak reference to a compared image's view (a closed one drops out)
    struct WeakCanvas {
        weak var view: CanvasView?
    }

    func register(_ view: CanvasView) {
        views.add(view)
    }

    /// Sets an image's position among the compared images (it changes when an image before it is unchecked)
    func setOrder(_ order: Int, of view: CanvasView) {
        let key = ObjectIdentifier(view)
        if let pane = panes[key], pane.view.view === view {
            guard pane.order != order else { return }
            panes[key]?.order = order
        } else {
            // New, or a closed image's entry whose identifier a new view now has
            panes[key] = (WeakCanvas(view: view), order, nil, nil)
        }
        choosePrimary()
    }

    /// An image's scale or zoom limits changed (loaded, resized, rotated or zoomed). The toolbar shows the primary image's
    func zoomStateChanged(_ view: CanvasView, scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        let key = ObjectIdentifier(view)
        if panes[key]?.view.view !== view {
            // Reported before its position was set: placed last until setOrder places it
            panes[key] = (WeakCanvas(view: view), Int.max, nil, nil)
        }
        if panes[key]?.minScale != minScale || panes[key]?.maxScale != maxScale {
            panes[key]?.minScale = minScale
            panes[key]?.maxScale = maxScale
            choosePrimary()
        }
        if view === primary {
            model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
        }
    }

    /// Makes the image that can be zoomed furthest the target of the keys and the bottom toolbar.
    /// The others stop at their own limits and follow it, so zooming with the keys keeps working past a smaller
    /// image's limit (if a smaller image were the target, it would stop there, and zooming out would start from its limit)
    private func choosePrimary() {
        panes = panes.filter { $0.value.view.view != nil }
        let live = Array(panes.values)
        let candidates = live.map { pane in
            (order: pane.order, zoomLimit: pane.minScale.flatMap { min in pane.maxScale.map { $0 / min } })
        }
        guard let chosen = Self.primaryIndex(of: candidates),
              let view = live[chosen].view.view, view !== primary else { return }
        primary = view
        model?.canvas = view
        view.reportZoomState()   // Show its zoom level
    }

    /// Which image the keys and the bottom toolbar zoom: the one with the highest zoom limit (the largest zoom factor
    /// it can reach), and among equal ones, or before any has loaded, the first. nil if there are none (internal so tests can use it)
    /// - Parameter panes: Each image's position and zoom limit (its maximum scale over its fit scale; nil if not loaded yet)
    nonisolated static func primaryIndex(of panes: [(order: Int, zoomLimit: CGFloat?)]) -> Int? {
        panes.indices.min { a, b in
            let la = panes[a].zoomLimit ?? 0, lb = panes[b].zoomLimit ?? 0
            // A clearly higher limit wins (allowing for rounding); otherwise the one further left
            if abs(la - lb) > 1e-6 { return la > lb }
            return panes[a].order < panes[b].order
        }
    }

    /// When the zoom level or position of one image changes, apply it to the others
    func viewChanged(_ source: CanvasView, zoomFactor: CGFloat, relativeOffset: CGPoint) {
        state = (zoomFactor, relativeOffset)
        for view in views.allObjects where view !== source {
            view.applySyncedView(zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
    }

    /// Fits all images to the window again
    func resetAll() {
        state = nil
        for view in views.allObjects {
            view.resetZoom(animated: false, byUser: false)
        }
    }
}

/// One image in the compare view. Uses the same CanvasView as the normal view (same zoom, pan, double-click and so on)
private struct ComparePane: NSViewRepresentable {
    let url: URL
    let modified: Date?
    let identity: UInt64?
    let rotation: Int
    /// Its position among the compared images
    let order: Int
    let sync: CompareZoomSync
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.allowsSwipe = false   // Swiping doesn't move to the previous or next image
        view.onViewChange = { [weak sync, weak view] zoomFactor, relativeOffset in
            guard let sync, let view else { return }
            sync.viewChanged(view, zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
        view.syncedViewState = { [weak sync] in sync?.state }
        // Scale and zoom limits go to the sync, which picks the image the toolbar shows and the keys zoom
        view.onZoomStateChange = { [weak sync, weak view] scale, minScale, maxScale in
            guard let sync, let view else { return }
            sync.zoomStateChanged(view, scale: scale, minScale: minScale, maxScale: maxScale)
        }
        sync.register(view)
        update(view)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        update(view)
    }

    private func update(_ view: CanvasView) {
        view.show(.init(url: url, modified: modified, identity: identity), quarterTurns: rotation)
        sync.model = model
        sync.setOrder(order, of: view)
        // Show the full screen zoom level whichever image is zoomed
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
    }
}
