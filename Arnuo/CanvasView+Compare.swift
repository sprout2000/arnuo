import AppKit

/// The compare view's linked zoom: reporting this image's zoom and position, and matching the other images'
extension CanvasView {
    /// The position relative to the displayed image's size
    private var relativeOffset: CGPoint {
        Self.relativeOffset(offset, imageSize: pointSize, scale: currentScale)
    }

    /// The zoom factor and position for this image from the other images' zoom factor and relative position.
    /// Stays within the zoom limit and doesn't show beyond the image's edges
    /// - Parameters:
    ///   - imageSize: This image's size (points)
    ///   - area: The size of the area the image is shown in
    ///   - maxScale: The maximum scale (relative to actual size)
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

    /// The position relative to the displayed image's size (the inverse of syncedView)
    nonisolated static func relativeOffset(_ offset: CGPoint, imageSize: CGSize, scale: CGFloat) -> CGPoint {
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        guard w > 0, h > 0 else { return .zero }
        return CGPoint(x: offset.x / w, y: offset.y / h)
    }

    /// Reports the zoom factor and position if they changed since last reported (called on every draw; internal so tests can call it)
    func reportViewChangeIfNeeded() {
        guard let onViewChange, image != nil else { return }
        let relative = relativeOffset
        if let last = lastReportedView, last.zoomFactor == zoomFactor, last.relativeOffset == relative { return }
        lastReportedView = (zoomFactor, relative)
        var reportedZoom = zoomFactor
        var reportedOffset = relative
        if let request = syncedRequest {
            if zoomFactor == request.applied.zoomFactor {
                // Still at the zoom limited by this image: keep the others' zoom, and their position on an axis not moved here
                reportedZoom = request.requested.zoomFactor
                if relative.x == request.applied.relativeOffset.x { reportedOffset.x = request.requested.relativeOffset.x }
                if relative.y == request.applied.relativeOffset.y { reportedOffset.y = request.requested.relativeOffset.y }
            } else {
                syncedRequest = nil   // Zoomed here: report this image's own values from now on
            }
        }
        onViewChange(reportedZoom, reportedOffset)
    }

    /// Matches the other images' zoom factor and position (compare view), within what this image allows, without animation
    func applySyncedView(zoomFactor newZoom: CGFloat, relativeOffset relative: CGPoint) {
        guard image != nil, pointSize.width > 0, pointSize.height > 0 else { return }
        cancelResetAnimation()
        cancelZoomAnimation()
        let synced = Self.syncedView(zoomFactor: newZoom, relativeOffset: relative,
                                     imageSize: pointSize, area: imageArea.size,
                                     maxScale: fitScale * zoomLimit)   // Also within the compared images' shared limit
        zoomFactor = synced.zoomFactor
        offset = synced.offset
        targetZoom = zoomFactor
        targetOffset = offset
        // Don't report the matched result back to the other images (to avoid endless back and forth)
        lastReportedView = (zoomFactor, relativeOffset)
        syncedRequest = ((newZoom, relative), (zoomFactor, relativeOffset))
        needsDisplay = true
        notifyScale()   // If zoomed in, reload a detailed image
    }
}
