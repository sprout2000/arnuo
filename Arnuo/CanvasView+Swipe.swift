import AppKit

/// Where the current trackpad swipe is and how it moves. Only this file changes it; drawing reads offset
struct SwipeState {
    /// How far the swipe has moved the image sideways (points, positive to the right)
    fileprivate(set) var offset: CGFloat = 0
    /// Whether the current two-finger gesture is treated as zooming or as a swipe
    fileprivate var gestureMode: ScrollGestureMode = .zoom
    /// The total movement before deciding which it is
    fileprivate var gestureTravel = CGSize.zero
    /// The swipe's recent speed (points per second, positive to the right)
    fileprivate var velocity: CGFloat = 0
    fileprivate var lastTime: TimeInterval = 0
    /// When the last scroll event of the current gesture arrived (seconds since startup, as event timestamps)
    fileprivate var lastEventTime: TimeInterval = 0
    /// Ignores the momentum scrolling that continues after lifting the fingers from a swipe (it isn't zooming)
    fileprivate var ignoresMomentum = false
    /// The animation returning to the original position after a cancelled swipe
    fileprivate var settleTimer: Timer?
    /// The time of the previous frame of that animation
    fileprivate var settleLastTime: TimeInterval = 0
    /// The previous (-1) and next (1) images shown alongside during a swipe
    fileprivate var neighborPreviews: [Int: NeighborPreview] = [:]
}

/// Whether one two-finger gesture is treated as zooming or as a swipe.
/// abandoned: a swipe that was called off mid-gesture (by zooming, or a new image appearing). The rest of that gesture
/// is ignored until the fingers lift, so they don't go on to zoom an image they were swiping
private enum ScrollGestureMode { case undecided, zoom, swipe, abandoned }

/// The previous or next image (thumbnail) shown alongside during a swipe
private struct NeighborPreview {
    let url: URL
    /// The modification date it was made for (a preview of an overwritten image isn't used)
    let modified: Date?
    /// The file identifier it was made for (a preview of a file replaced with the same date isn't used)
    let identity: UInt64?
    let image: CGImage
    /// The original image's size (pixels), so the fitted size is the same as the real image's
    let size: CGSize
    /// How many times it was rotated right in Arnuo (if the image is rotated on screen, it's shown the same way)
    let quarterTurns: Int
}

/// Trackpad swipes to the previous or next image: telling a swipe from zooming, moving the image with the
/// fingers beside its neighbor, and either moving on or settling back
extension CanvasView {
    /// The screen's horizontal direction. -1 in right-to-left languages (such as Arabic), where the next image is on the left
    var layoutSign: Int {
        userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    }

    /// Whether a swipe is in progress (or one whose end never arrived is left)
    var isSwiping: Bool { swipe.gestureMode == .swipe }

    /// Whether a pinch event is part of a swipe's gesture, and isn't zooming: while swiping, and for a swipe called off
    /// before the fingers lifted (by zooming, or a new image appearing) while that gesture's events still arrive.
    /// A pinch that goes on counts as such an event too: it sends few scroll events, and would otherwise start zooming
    /// halfway. A pinch that ends doesn't, so the next pinch isn't ignored only for following it quickly.
    /// A called-off swipe whose end never arrived sends none, so a pinch 0.3 seconds after its last event zooms; the mode
    /// stays as it is, so the rest of the called-off gesture's scrolling is still ignored. A swipe still in progress whose
    /// end never arrived (e.g. a sheet took the events) keeps pinches ignored until the next two-finger scroll, zooming
    /// with keys or the menu, or another image appears
    func swallowsPinch(_ event: NSEvent) -> Bool {
        switch swipe.gestureMode {
        case .swipe:
            return true
        case .abandoned:
            guard event.timestamp - swipe.lastEventTime < 0.3 else { return false }
            let ending = event.phase.contains(.ended) || event.phase.contains(.cancelled)
            swipe.lastEventTime = ending ? -.infinity : event.timestamp
            return true
        case .zoom, .undecided:
            return false
        }
    }

    /// Whether a swipe may start (Slide is chosen in Settings and the image fits the window)
    private var canSwipe: Bool {
        allowsSwipe && TransitionStyle.current == .slide
            && image != nil && !zoomLocked && isFittedToWindow && slide.snapshot == nil
            // Not while the previous swipe waits for its image to load (the image is still moved aside,
            // so a slight touch would count as moved halfway and skip an image)
            && pendingSlide?.fromSwipe != true
            // Nor while the next image (e.g. from a key press) is loading: the neighbors are already the next image's,
            // so the swipe would skip it
            && displayedGeneration == loadGeneration
            && bounds.width > 0
    }

    /// Treats horizontal trackpad movement as a swipe and returns true. Vertical movement and the mouse wheel return false (zoom)
    func handleSwipe(_ event: NSEvent) -> Bool {
        // Momentum scrolling after lifting the fingers
        if !event.momentumPhase.isEmpty {
            guard swipe.ignoresMomentum else { return false }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                swipe.ignoresMomentum = false
            }
            return true
        }
        // The mouse wheel and the like, where the start and end of the finger movement aren't known
        guard !event.phase.isEmpty, event.hasPreciseScrollingDeltas else { return false }

        if event.phase.contains(.began) {
            abandonSwipe()
            swipe.ignoresMomentum = false
            swipe.gestureTravel = .zero
            swipe.gestureMode = canSwipe ? .undecided : .zoom
        }
        let ending = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        swipe.lastEventTime = event.timestamp

        switch swipe.gestureMode {
        case .zoom:
            return false
        case .abandoned:
            if ending { swipe.gestureMode = .zoom }
            return true
        case .undecided:
            // Wait for a little movement: horizontal makes it a swipe, vertical makes it zooming
            swipe.gestureTravel.width += event.scrollingDeltaX
            swipe.gestureTravel.height += event.scrollingDeltaY
            if ending {
                swipe.gestureMode = .zoom
                return true
            }
            guard hypot(swipe.gestureTravel.width, swipe.gestureTravel.height) >= 6 else { return true }
            if abs(swipe.gestureTravel.width) > abs(swipe.gestureTravel.height) * 1.2 {
                swipe.gestureMode = .swipe
                beginSwipe(at: event.timestamp)
                moveSwipe(by: fingerDistance(swipe.gestureTravel.width, event), at: event.timestamp)
                return true
            }
            swipe.gestureMode = .zoom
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

    /// Converts the scroll amount to the direction the fingers moved (positive to the right).
    /// The image follows the fingers regardless of the Natural scrolling setting
    private func fingerDistance(_ delta: CGFloat, _ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? delta : -delta
    }

    private func beginSwipe(at time: TimeInterval) {
        swipe.settleTimer?.invalidate()
        swipe.settleTimer = nil
        swipe.velocity = 0
        swipe.lastTime = time
        loadNeighborPreviews()
    }

    private func moveSwipe(by distance: CGFloat, at time: TimeInterval) {
        // Toward a side with no neighbor (the first or last image), reduce the movement so it feels like pulling
        // (moving right reveals the image on the left; whether that's previous or next depends on the writing direction)
        let towardsDirection = ((swipe.offset + distance) > 0 ? -1 : 1) * layoutSign
        let resistance: CGFloat = swipeNeighbor?(towardsDirection) == nil ? 0.3 : 1
        swipe.offset += distance * resistance
        let dt = time - swipe.lastTime
        if dt > 0 {
            // Blend the speed with the previous value to smooth it
            swipe.velocity = swipe.velocity * 0.5 + (distance / CGFloat(dt)) * 0.5
        }
        swipe.lastTime = time
        needsDisplay = true
    }

    /// When the fingers lift: moves to the previous or next image if moved more than halfway or flicked; otherwise returns
    private func endSwipe(cancelled: Bool) {
        swipe.gestureMode = .zoom
        swipe.ignoresMomentum = true
        let width = bounds.width
        // Moving left goes to the image on the right (usually next; previous in right-to-left languages)
        let direction = (swipe.offset < 0 ? 1 : -1) * layoutSign
        let farEnough = abs(swipe.offset) > width * 0.5
        let flicked = abs(swipe.velocity) > 600 && (swipe.velocity < 0) == (swipe.offset < 0)
            && abs(swipe.offset) > 20
        // Capture the current image at its position before it moved (the slide continues by pushing this out)
        guard !cancelled, swipe.offset != 0, swipeNeighbor?(direction) != nil, farEnough || flicked,
              let snapshot = imageLayerSnapshot() else {
            settleSwipeBack()
            return
        }
        let offset = swipe.offset
        // The slide continues the movement of the fingers, also with Reduce Motion on (a crossfade from there would
        // first jump the image back to the middle)
        pendingSlide = PendingSlide(snapshot: snapshot, direction: CGFloat(direction),
                                    requestedAt: ProcessInfo.processInfo.systemUptime,
                                    startProgress: min(abs(offset) / width, 1), fromSwipe: true)
        // Until the next image loads, wait where the fingers lifted (once loaded, continue from there with a slide)
        if onSwipeCommit?(direction) != true {
            pendingSlide = nil
            settleSwipeBack()
        }
    }

    /// Returns a swipe whose end never arrived (e.g. a sheet took the events mid-gesture) to its place.
    /// Called when the next scroll gesture begins, also one that can't swipe (e.g. zoomed in), and on zooming with keys,
    /// the menu or the mouse wheel: otherwise the image would stay moved aside
    func abandonSwipe() {
        guard isSwiping else { return }
        endSwipe(cancelled: true)
        // Fingers still on the trackpad would otherwise zoom with the rest of the gesture
        swipe.gestureMode = .abandoned
    }

    /// Cancels the swipe and returns the image to its original position
    private func settleSwipeBack() {
        swipe.settleTimer?.invalidate()
        swipe.settleLastTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - self.swipe.settleLastTime, 0.05)
            self.swipe.settleLastTime = now
            self.swipe.offset *= CGFloat(exp(-dt / 0.06))   // Back to the original position with a 60ms time constant
            if abs(self.swipe.offset) < 0.5 {
                self.resetSwipe()
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        swipe.settleTimer = timer
    }

    /// Resets the position moved by a swipe right away. A swipe still in progress (e.g. one whose end never arrived
    /// when another image appears) is over: the rest of its gesture is ignored, and pinching zooms again
    func resetSwipe() {
        if swipe.gestureMode == .swipe {
            swipe.gestureMode = .abandoned
            // Nor does the momentum after the fingers lift zoom the new image (as after a swipe that ended)
            swipe.ignoresMomentum = true
        }
        swipe.settleTimer?.invalidate()
        swipe.settleTimer = nil
        guard swipe.offset != 0 else { return }
        swipe.offset = 0
        needsDisplay = true
    }

    /// Places the layer of the previous or next image shown alongside during a swipe (fitted to the window like the current image)
    func placeNeighborLayer() {
        let side = swipe.offset < 0 ? 1 : -1   // The side to show it on (1 = right, -1 = left)
        guard let preview = swipe.neighborPreviews[side * layoutSign] else {
            neighborLayer.isHidden = true
            return
        }
        let area = imageArea
        let turns = ((preview.quarterTurns % 4) + 4) % 4
        // A rotated image is fitted with its width and height after rotating
        let size = turns % 2 == 0 ? preview.size : CGSize(width: preview.size.height, height: preview.size.width)
        // A broken SVG can report an infinite size: the layer's frame would be NaN, which Core Animation rejects
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        // Fit to the window like the real image (no larger than the original size)
        let scale = min(1, min(area.width / size.width, area.height / size.height))
        let w = size.width * scale, h = size.height * scale
        let shift = swipe.offset + CGFloat(side) * bounds.width
        let rect = CGRect(x: area.midX - w / 2 + shift, y: area.midY - h / 2, width: w, height: h)
        neighborLayer.magnificationFilter = .linear
        place(neighborLayer, contents: preview.image, in: rect, quarterTurns: turns)
    }

    /// Prepares the thumbnails of the previous and next images (using the same cache as the thumbnail strip)
    private func loadNeighborPreviews() {
        for direction in [-1, 1] {
            guard let neighbor = swipeNeighbor?(direction) else {
                swipe.neighborPreviews[direction] = nil
                continue
            }
            if let preview = swipe.neighborPreviews[direction],
               preview.url == neighbor.url, preview.modified == neighbor.modified, preview.identity == neighbor.identity,
               preview.quarterTurns == neighbor.quarterTurns { continue }
            swipe.neighborPreviews[direction] = nil
            // If prefetched, use that image (more detailed than the thumbnail). The file identifier may have become
            // known after it was prefetched; only two known, different identifiers are another file
            if let decoded = decodedCache.first(where: { key, _ in
                   key.url == neighbor.url && key.modified == neighbor.modified
                       && (key.identity == nil || neighbor.identity == nil || key.identity == neighbor.identity)
               })?.value {
                // Read with ImageIO: already a bitmap, used as it is
                if let cg = decoded.cgImage {
                    swipe.neighborPreviews[direction] = NeighborPreview(url: neighbor.url, modified: neighbor.modified,
                                                                  identity: neighbor.identity, image: cg, size: decoded.size,
                                                                  quarterTurns: neighbor.quarterTurns)
                    continue
                }
                // Read with NSImage (SVG, GIF, ICO, ICNS): drawing it at its full size here would stall the swipe as it
                // starts (an SVG with a large viewBox is hundreds of megabytes), so draw it at screen size off the main actor
                let limit = displayPixelLimit
                Task { @MainActor [weak self] in
                    let cg = await Task.detached(priority: .userInitiated) {
                        decoded.processingImage(maxPixel: limit).map { SendableImage(cgImage: $0) }
                    }.value?.cgImage
                    // The swipe may have moved on to another neighbor meanwhile
                    guard let self, let cg, self.swipeNeighbor?(direction)?.url == neighbor.url,
                          self.swipe.neighborPreviews[direction] == nil else { return }
                    self.swipe.neighborPreviews[direction] = NeighborPreview(url: neighbor.url, modified: neighbor.modified,
                                                                       identity: neighbor.identity, image: cg,
                                                                       size: decoded.size,
                                                                       quarterTurns: neighbor.quarterTurns)
                    if self.swipe.offset != 0 { self.needsDisplay = true }
                }
                continue
            }
            Task { @MainActor [weak self] in
                // With the file identifier, as the thumbnail strip asks, so its thumbnail is reused
                let image = await Thumbnailer.thumbnail(for: neighbor.url, modified: neighbor.modified,
                                                        identity: neighbor.identity)
                guard let self, let image,
                      let cg = Self.thumbnailBitmap(of: image),
                      self.swipeNeighbor?(direction)?.url == neighbor.url,
                      self.swipe.neighborPreviews[direction] == nil else { return }
                // The header is read off the main actor: on a file server that stalls, the read can block
                // until it times out, and the window would hang mid-swipe
                let url = neighbor.url
                let pixelSize = await Task.detached(priority: .utility) { Self.pixelSize(of: url) }.value
                // The swipe may have moved on to another neighbor while the header was read
                guard self.swipeNeighbor?(direction)?.url == neighbor.url,
                      self.swipe.neighborPreviews[direction] == nil else { return }
                let size = pixelSize ?? image.size
                self.swipe.neighborPreviews[direction] = NeighborPreview(url: neighbor.url, modified: neighbor.modified,
                                                                   identity: neighbor.identity, image: cg, size: size,
                                                                   quarterTurns: neighbor.quarterTurns)
                if self.swipe.offset != 0 { self.needsDisplay = true }
            }
        }
    }

    /// A thumbnail as a bitmap, at most the thumbnail size. ImageIO's thumbnails are bitmaps already; an SVG's is the
    /// NSImage itself, which without a size would be drawn at its full size on the main thread
    nonisolated static func thumbnailBitmap(of image: NSImage,
                                            maxPixel: CGFloat = Thumbnailer.defaultMaxPixel) -> CGImage? {
        let size = image.size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let ratio = min(1, maxPixel / max(size.width, size.height))
        var rect = CGRect(x: 0, y: 0, width: max(1, (size.width * ratio).rounded()),
                          height: max(1, (size.height * ratio).rounded()))
        // NSImage may still hand back a larger bitmap it already has; that one costs nothing to draw
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// The image's size (pixels, with the EXIF orientation applied). Fast, since only the file's header is read,
    /// but still a file read: call it off the main actor
    nonisolated private static func pixelSize(of url: URL) -> CGSize? {
        ImageSize.propertiesSize(of: url).map { CGSize(width: $0.width, height: $0.height) }
    }
}
