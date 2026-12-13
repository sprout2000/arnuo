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
                                    isPrimary: url == urls.first,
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

    func register(_ view: CanvasView) {
        views.add(view)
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
    let isPrimary: Bool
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
        sync.register(view)
        update(view)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        update(view)
    }

    private func update(_ view: CanvasView) {
        view.show(.init(url: url, modified: modified, identity: identity), quarterTurns: rotation)
        if isPrimary {
            // Show the first image's scale in the bottom toolbar's zoom level and slider.
            // Zooming with the keys or the toolbar applies to this image, and the others follow it
            view.onZoomStateChange = { [weak model] scale, minScale, maxScale in
                model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
            }
            // When it has just become the first image (the previous first one was unchecked), show its scale
            if model.canvas !== view {
                model.canvas = view
                view.reportZoomState()
            }
        } else {
            view.onZoomStateChange = nil
        }
        // Show the full screen zoom level whichever image is zoomed
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
    }
}
