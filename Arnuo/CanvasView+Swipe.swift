import AppKit

/// Trackpad swipes to the previous or next image: telling a swipe from zooming, moving the image with the
/// fingers beside its neighbor, and either moving on or settling back
extension CanvasView {
    /// The screen's horizontal direction. -1 in right-to-left languages (such as Arabic), where the next image is on the left
    var layoutSign: Int {
        userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    }

    /// Whether a swipe may start (Slide is chosen in Settings and the image fits the window)
    private var canSwipe: Bool {
        allowsSwipe && TransitionStyle.current == .slide
            && image != nil && !zoomLocked && isFittedToWindow && slideSnapshot == nil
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
            guard ignoresMomentum else { return false }
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                ignoresMomentum = false
            }
            return true
        }
        // The mouse wheel and the like, where the start and end of the finger movement aren't known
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
            // Wait for a little movement: horizontal makes it a swipe, vertical makes it zooming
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

    /// Converts the scroll amount to the direction the fingers moved (positive to the right).
    /// The image follows the fingers regardless of the Natural scrolling setting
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
        // Toward a side with no neighbor (the first or last image), reduce the movement so it feels like pulling
        // (moving right reveals the image on the left; whether that's previous or next depends on the writing direction)
        let towardsDirection = ((swipeOffset + distance) > 0 ? -1 : 1) * layoutSign
        let resistance: CGFloat = swipeNeighbor?(towardsDirection) == nil ? 0.3 : 1
        swipeOffset += distance * resistance
        let dt = time - lastSwipeTime
        if dt > 0 {
            // Blend the speed with the previous value to smooth it
            swipeVelocity = swipeVelocity * 0.5 + (distance / CGFloat(dt)) * 0.5
        }
        lastSwipeTime = time
        needsDisplay = true
    }

    /// When the fingers lift: moves to the previous or next image if moved more than halfway or flicked; otherwise returns
    private func endSwipe(cancelled: Bool) {
        scrollGestureMode = .zoom
        ignoresMomentum = true
        let width = bounds.width
        // Moving left goes to the image on the right (usually next; previous in right-to-left languages)
        let direction = (swipeOffset < 0 ? 1 : -1) * layoutSign
        let farEnough = abs(swipeOffset) > width * 0.5
        let flicked = abs(swipeVelocity) > 600 && (swipeVelocity < 0) == (swipeOffset < 0)
            && abs(swipeOffset) > 20
        // Capture the current image at its position before it moved (the slide continues by pushing this out)
        guard !cancelled, swipeOffset != 0, swipeNeighbor?(direction) != nil, farEnough || flicked,
              let snapshot = imageLayerSnapshot() else {
            settleSwipeBack()
            return
        }
        let offset = swipeOffset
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

    /// Cancels the swipe and returns the image to its original position
    private func settleSwipeBack() {
        swipeSettleTimer?.invalidate()
        swipeSettleLastTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - self.swipeSettleLastTime, 0.05)
            self.swipeSettleLastTime = now
            self.swipeOffset *= CGFloat(exp(-dt / 0.06))   // Back to the original position with a 60ms time constant
            if abs(self.swipeOffset) < 0.5 {
                self.resetSwipe()
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        swipeSettleTimer = timer
    }

    /// Resets the position moved by a swipe right away
    func resetSwipe() {
        swipeSettleTimer?.invalidate()
        swipeSettleTimer = nil
        guard swipeOffset != 0 else { return }
        swipeOffset = 0
        needsDisplay = true
    }

    /// Places the layer of the previous or next image shown alongside during a swipe (fitted to the window like the current image)
    func placeNeighborLayer() {
        let side = swipeOffset < 0 ? 1 : -1   // The side to show it on (1 = right, -1 = left)
        guard let preview = neighborPreviews[side * layoutSign] else {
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
        let shift = swipeOffset + CGFloat(side) * bounds.width
        let rect = CGRect(x: area.midX - w / 2 + shift, y: area.midY - h / 2, width: w, height: h)
        neighborLayer.magnificationFilter = .linear
        place(neighborLayer, contents: preview.image, in: rect, quarterTurns: turns)
    }

    /// Prepares the thumbnails of the previous and next images (using the same cache as the thumbnail strip)
    private func loadNeighborPreviews() {
        for direction in [-1, 1] {
            guard let neighbor = swipeNeighbor?(direction) else {
                neighborPreviews[direction] = nil
                continue
            }
            if let preview = neighborPreviews[direction],
               preview.url == neighbor.url, preview.modified == neighbor.modified, preview.identity == neighbor.identity,
               preview.quarterTurns == neighbor.quarterTurns { continue }
            neighborPreviews[direction] = nil
            // If prefetched, use that image (more detailed than the thumbnail). The file identifier may have become
            // known after it was prefetched; only two known, different identifiers are another file
            if let decoded = decodedCache.first(where: { key, _ in
                   key.url == neighbor.url && key.modified == neighbor.modified
                       && (key.identity == nil || neighbor.identity == nil || key.identity == neighbor.identity)
               })?.value,
               let cg = decoded.processingImage {
                neighborPreviews[direction] = NeighborPreview(url: neighbor.url, modified: neighbor.modified,
                                                              identity: neighbor.identity, image: cg, size: decoded.size,
                                                              quarterTurns: neighbor.quarterTurns)
                continue
            }
            Task { @MainActor [weak self] in
                // With the file identifier, as the thumbnail strip asks, so its thumbnail is reused
                let image = await Thumbnailer.thumbnail(for: neighbor.url, modified: neighbor.modified,
                                                        identity: neighbor.identity)
                guard let self, let image,
                      let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      self.swipeNeighbor?(direction)?.url == neighbor.url,
                      self.neighborPreviews[direction] == nil else { return }
                let size = Self.pixelSize(of: neighbor.url) ?? image.size
                self.neighborPreviews[direction] = NeighborPreview(url: neighbor.url, modified: neighbor.modified,
                                                                   identity: neighbor.identity, image: cg, size: size,
                                                                   quarterTurns: neighbor.quarterTurns)
                if self.swipeOffset != 0 { self.needsDisplay = true }
            }
        }
    }

    /// The image's size (pixels, with the EXIF orientation applied). Fast, since only the file's header is read
    private static func pixelSize(of url: URL) -> CGSize? {
        ImageSize.propertiesSize(of: url).map { CGSize(width: $0.width, height: $0.height) }
    }
}
