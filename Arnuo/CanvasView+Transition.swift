import AppKit

/// The slide or crossfade to the previous or next image, started once the next image has loaded
extension CanvasView {
    /// The slide's duration (seconds)
    nonisolated static let slideDuration: TimeInterval = 0.25
    /// If the next image takes longer than this to load, switch without sliding (seconds),
    /// to avoid a late slide after waiting for a large image
    private static let slideMaxWait: TimeInterval = 0.5

    /// The slide's progress (0 to 1), slowing toward the end
    var slideEasedProgress: CGFloat {
        let t = min(max((ProcessInfo.processInfo.systemUptime - slideStartedAt) / currentSlideDuration, 0), 1)
        return slideStartProgress + (1 - slideStartProgress) * CGFloat(1 - pow(1 - t, 3))
    }

    /// Called just before moving to the previous or next image. Captures the current display, and slides once the next image loads
    /// - Parameters:
    ///   - direction: 1 = next, -1 = previous
    ///   - style: The animation to use regardless of the setting (e.g. the slideshow's crossfade). nil uses the setting
    ///   - duration: The duration (seconds). nil for the normal length
    func prepareSlide(direction: Int, style forcedStyle: TransitionStyle? = nil, duration: TimeInterval? = nil) {
        finishSlide()   // If in the middle of the previous slide, finish it before capturing
        resetSwipe()    // If returning from a swipe, reset to the original position before capturing
        pendingSlide = nil
        // With None chosen in Settings, don't animate (the default is crossfade)
        var style = forcedStyle ?? TransitionStyle.current
        guard style != .none, image != nil, bounds.width > 0, bounds.height > 0,
              let snapshot = imageLayerSnapshot() else { return }
        // With Reduce Motion on, use a still crossfade instead of a sideways slide
        if style == .slide, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            style = .crossfade
        }
        pendingSlide = PendingSlide(snapshot: snapshot, direction: direction < 0 ? -1 : 1,
                                    requestedAt: ProcessInfo.processInfo.systemUptime, style: style,
                                    duration: duration ?? Self.slideDuration)
    }

    /// Ends the transition animation immediately (when holding a key to step through images)
    func cancelTransition() {
        pendingSlide = nil
        finishSlide()
        resetSwipe()
    }

    /// Starts the prepared slide when the next image loads
    func startPendingSlide() {
        guard let pending = pendingSlide else { return }
        pendingSlide = nil
        guard image != nil,
              pending.fromSwipe
                || ProcessInfo.processInfo.systemUptime - pending.requestedAt <= Self.slideMaxWait else { return }
        slideSnapshot = pending.snapshot
        // The direction on screen. In right-to-left languages, the next image comes in from the left
        slideDirection = pending.direction * CGFloat(layoutSign)
        slideStartProgress = pending.startProgress
        slideStyle = pending.style
        currentSlideDuration = pending.duration
        slideStartedAt = ProcessInfo.processInfo.systemUptime
        slideTimer?.invalidate()
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.needsDisplay = true
            if ProcessInfo.processInfo.systemUptime - self.slideStartedAt >= self.currentSlideDuration {
                self.finishSlide()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    /// Ends the slide immediately (shows only the new image)
    func finishSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        guard slideSnapshot != nil else { return }
        slideSnapshot = nil
        needsDisplay = true
    }
}
