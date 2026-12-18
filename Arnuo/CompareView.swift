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
                                    // The first image is the target of the bottom toolbar's zoom level and of keyboard actions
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
    /// The current zoom level and position (to align images that finish loading later)
    private(set) var state: (zoomFactor: CGFloat, relativeOffset: CGPoint)?
    /// The model whose canvas (the target of the keys and the bottom toolbar's zoom controls) and zoom level are set
    weak var model: ViewerModel?
    /// The compared images: each one's view (a closed one drops out), its position among them, and the zoom factor it
    /// can reach by itself (nil until loaded)
    private var panes: [ObjectIdentifier: (view: WeakCanvas, order: Int, ownLimit: CGFloat?)] = [:]
    /// The first loaded image: the target of the keys and the bottom toolbar, whose zoom level the toolbar shows
    private weak var primary: CanvasView?
    /// The zoom factor all the compared images can reach (the lowest of their own limits)
    private(set) var sharedLimit: CGFloat?

    /// A weak reference to a compared image's view (a closed one drops out)
    struct WeakCanvas {
        weak var view: CanvasView?
    }

    func register(_ view: CanvasView) {
        _ = key(for: view)
    }

    /// The image's entry, made if it has none: new, or a closed image's entry whose identifier a new view now has.
    /// A new one is placed last until setOrder places it
    private func key(for view: CanvasView) -> ObjectIdentifier {
        let key = ObjectIdentifier(view)
        if panes[key]?.view.view !== view {
            panes[key] = (WeakCanvas(view: view), Int.max, nil)
        }
        return key
    }

    /// The compared images' views that are still open
    private var liveViews: [CanvasView] {
        panes.values.compactMap(\.view.view)
    }

    /// Forgets an image taken out of the comparison, and works out the shared limit and the first image again.
    /// When the comparison itself has ended, the panes are only forgotten: the normal view has already made itself
    /// the model's canvas, and choosing one of the panes going away would take that from it (the keys and the toolbar
    /// would zoom nothing once that pane is freed)
    func remove(_ view: CanvasView) {
        // A pane taken away may live a little longer and still finish loading or lay itself out: cut it off, so it
        // can't report to the sync, be added again and become the model's canvas
        view.onZoomStateChange = nil
        view.onViewChange = nil
        view.syncedViewState = nil
        let key = ObjectIdentifier(view)
        if panes[key]?.view.view === view { panes[key] = nil }
        if primary === view { primary = nil }
        guard model?.isComparing != false else { return }
        update()
    }

    /// Sets an image's position among the compared images (it changes when an image before it is unchecked)
    func setOrder(_ order: Int, of view: CanvasView) {
        let key = key(for: view)
        guard panes[key]?.order != order else { return }
        panes[key]?.order = order
        update()
    }

    /// An image's scale or zoom limits changed (loaded, resized, rotated or zoomed). The toolbar shows the first image's
    func zoomStateChanged(_ view: CanvasView, scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        let key = key(for: view)
        // An image that couldn't be read doesn't limit the others
        let ownLimit = view.image != nil ? view.ownZoomLimit : nil
        if panes[key]?.ownLimit != ownLimit {
            panes[key]?.ownLimit = ownLimit
            update()
        }
        if view === primary {
            // Its values as they are now, not those reported: update() may have changed the shared limit since, and the
            // view's report of that (queued first) would otherwise be overwritten by these older ones
            // (an image that couldn't be read has no scale of its own: its report is passed on as it is)
            if view.image != nil {
                model?.updateZoomState(scale: view.currentScale, minScale: view.fitScale, maxScale: view.fitScale * view.zoomLimit)
            } else {
                model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
            }
        }
    }

    /// Makes the first loaded image the target of the keys and the bottom toolbar, and limits every image's zoom to the
    /// lowest of their limits. So they always show the same zoom: none can be zoomed (by pinching, the keys or the
    /// toolbar, whose menu and slider stop there too) past where a smaller image has to stop
    private func update() {
        panes = panes.filter { $0.value.view.view != nil }
        let live = Array(panes.values)
        let limit = Self.sharedLimit(of: live.map(\.ownLimit))
        sharedLimit = limit
        // Every time, not only when the limit changes: an image added later must get it too (setting the same value does nothing)
        for pane in live { pane.view.view?.sharedZoomLimit = limit }
        guard let index = Self.primaryIndex(of: live.map { ($0.order, $0.ownLimit != nil) }),
              let first = live[index].view.view, first !== primary else { return }
        primary = first
        model?.canvas = first
        first.reportZoomState()   // Show its zoom level
    }

    /// The image the keys and the bottom toolbar zoom: the first one that has loaded (an image that couldn't be read
    /// can't be zoomed, so the keys would do nothing), or the first one while none has. nil if there are none
    /// (internal so tests can use it)
    nonisolated static func primaryIndex(of panes: [(order: Int, loaded: Bool)]) -> Int? {
        panes.indices.min { a, b in
            if panes[a].loaded != panes[b].loaded { return panes[a].loaded }
            return panes[a].order < panes[b].order
        }
    }

    /// The zoom factor every compared image can reach: the lowest of their own limits (images not loaded yet don't count).
    /// nil if none has loaded (internal so tests can use it)
    nonisolated static func sharedLimit(of limits: [CGFloat?]) -> CGFloat? {
        limits.compactMap { $0 }.min()
    }

    /// When the zoom level or position of one image changes, apply it to the others
    func viewChanged(_ source: CanvasView, zoomFactor: CGFloat, relativeOffset: CGPoint) {
        state = (zoomFactor, relativeOffset)
        for view in liveViews where view !== source {
            view.applySyncedView(zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
    }

    /// Fits all images to the window again
    func resetAll() {
        state = nil
        for view in liveViews {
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
        // Scale and zoom limits go to the sync, which limits every image to the lowest limit and shows the first one's scale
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

    /// The sync, kept so a pane taken away can be removed from it
    func makeCoordinator() -> CompareZoomSync { sync }

    /// An image taken out of the comparison: the sync forgets it at once, so the shared zoom limit and the image the
    /// keys zoom are worked out again without it (waiting for the view to be freed, or for another pane to change, could leave them stale)
    static func dismantleNSView(_ view: CanvasView, coordinator: CompareZoomSync) {
        coordinator.remove(view)
    }

    private func update(_ view: CanvasView) {
        view.listedIdentity = { [weak model] url in model?.fileIdentifiers[url] }
        view.show(.init(url: url, modified: modified, identity: identity), quarterTurns: rotation)
        sync.model = model
        sync.setOrder(order, of: view)
        // Show the full screen zoom level whichever image is zoomed
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
    }
}
