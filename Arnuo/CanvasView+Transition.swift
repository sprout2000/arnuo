import AppKit

/// The slide or crossfade running now. Only this file changes it; drawing reads snapshot, direction and style
struct SlideState {
    /// A copy of the previous image (nil when no transition is running)
    fileprivate(set) var snapshot: CanvasView.LayerSnapshot?
    /// 1 = next (push out to the left), -1 = previous (push out to the right)
    fileprivate(set) var direction: CGFloat = 1
    /// Slide or crossfade
    fileprivate(set) var style: TransitionStyle = .slide
    fileprivate var startedAt: TimeInterval = 0
    fileprivate var startProgress: CGFloat = 0
    fileprivate var timer: Timer?
    /// How long it takes (seconds). Longer in a slideshow
    fileprivate var duration: TimeInterval = CanvasView.slideDuration
}

/// The slide or crossfade to the previous or next image, started once the next image has loaded
extension CanvasView {
    /// The slide's duration (seconds)
    nonisolated static let slideDuration: TimeInterval = 0.25
    /// If the next image takes longer than this to load, switch without sliding (seconds),
    /// to avoid a late slide after waiting for a large image
    private static let slideMaxWait: TimeInterval = 0.5

    /// The slide to start when the next image loads
    struct PendingSlide {
        let snapshot: LayerSnapshot
        let direction: CGFloat
        let requestedAt: TimeInterval
        /// Where to start the slide (0 to 1). Continues from where a swipe moved it
        var startProgress: CGFloat = 0
        /// Whether a swipe decided it (continue with a slide even if loading takes time)
        var fromSwipe = false
        /// Slide or crossfade
        var style: TransitionStyle = .slide
        /// The duration (seconds)
        var duration: TimeInterval = CanvasView.slideDuration
    }

    /// The slide's progress (0 to 1), slowing toward the end
    var slideEasedProgress: CGFloat {
        let t = min(max((ProcessInfo.processInfo.systemUptime - slide.startedAt) / slide.duration, 0), 1)
        return slide.startProgress + (1 - slide.startProgress) * CGFloat(1 - pow(1 - t, 3))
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
        slide.snapshot = pending.snapshot
        // The direction on screen. In right-to-left languages, the next image comes in from the left
        slide.direction = pending.direction * CGFloat(layoutSign)
        slide.startProgress = pending.startProgress
        slide.style = pending.style
        slide.duration = pending.duration
        slide.startedAt = ProcessInfo.processInfo.systemUptime
        slide.timer?.invalidate()
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.needsDisplay = true
            if ProcessInfo.processInfo.systemUptime - self.slide.startedAt >= self.slide.duration {
                self.finishSlide()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slide.timer = timer
    }

    /// Ends the slide immediately (shows only the new image)
    func finishSlide() {
        slide.timer?.invalidate()
        slide.timer = nil
        guard slide.snapshot != nil else { return }
        slide.snapshot = nil
        needsDisplay = true
    }
}
