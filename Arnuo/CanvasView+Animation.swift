import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Playing animated images (GIF, APNG, animated WebP): stepping through the frames AnimationFrameDecoder
/// decodes in the background, and remembering where a pause stopped
extension CanvasView {
    /// Internal (not private) so tests can check how plays are counted
    struct FrameProgress: Equatable {
        /// The frame to continue from
        var nextIndex = 0
        /// The plays left, counting the one in progress (nil to repeat forever)
        var loopsLeft: Int?
        /// Whether it has played as many times as the file says (it stays on its last frame)
        var finished = false

        /// Records that frame `index` of `frameCount` came next, and returns whether to show it.
        /// A play ends at the last frame; after the last play, the animation is over and stays on that frame.
        /// The decoder skips a frame it can't read, so if the last one is missing, a frame from the next play
        /// (an index before the one expected) arrives instead: that play ended on the frame already shown,
        /// and after the last play this frame isn't shown
        mutating func advance(to index: Int, frameCount: Int) -> Bool {
            if index < nextIndex, let loops = loopsLeft {
                loopsLeft = loops - 1
                if loops <= 1 {
                    finished = true
                    return false
                }
            }
            nextIndex = (index + 1) % max(1, frameCount)
            if index == frameCount - 1, let loops = loopsLeft {
                loopsLeft = loops - 1
                finished = loops <= 1
            }
            return true
        }
    }

    func startAnimationIfNeeded() {
        stopAnimation()
        guard !isAnimationPaused, !isWindowHidden else { return }
        if isFrameAnimated { startFrameAnimation() }
    }

    /// How many times an APNG or animated WebP plays, as the file says (nil to repeat forever, also without a count).
    /// nil for anything else, such as GIF: animated GIFs repeat forever, whatever the file says
    nonisolated static func animationLoopCount(_ source: CGImageSource) -> Int? {
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        let webP = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let count = png?[kCGImagePropertyAPNGLoopCount] as? Int ?? webP?[kCGImagePropertyWebPLoopCount] as? Int ?? 0
        return count > 0 ? count : nil
    }

    /// Whether it has two or more frames in a format read with ImageIO whose frames it steps through (APNG, animated WebP).
    /// Animated GIFs are read with NSImage, whatever their extension (see isAnimatedGIF)
    nonisolated static func hasAnimationFrames(_ source: CGImageSource) -> Bool {
        guard CGImageSourceGetCount(source) > 1, let type = CGImageSourceGetType(source) as String? else { return false }
        return [UTType.png, .webP].contains { $0.identifier == type }
    }

    /// Whether it's a GIF with two or more frames (whatever the file's extension)
    nonisolated static func isAnimatedGIF(_ source: CGImageSource) -> Bool {
        CGImageSourceGetType(source) as String? == UTType.gif.identifier && CGImageSourceGetCount(source) > 1
    }

    /// Frame animation for GIF, APNG and animated WebP. ImageIO composites the frames; AnimationFrameDecoder decodes
    /// them in the background a few ahead, and the main actor only puts each one on the layer when its turn comes.
    /// Each frame stays for its duration from the file (for GIF, 0 or 0.01 seconds is 0.1 seconds, as ImageIO reads it).
    /// A frame not decoded in time is shown as soon as it is, and its own duration counts from then
    private func startFrameAnimation() {
        // Only for the image shown: while the next image loads, url is already the next one's
        guard let url, displayedGeneration == loadGeneration, frameAnimationInfo.count > 1 else { return }
        // Continue from where it was paused, with the plays it has left. Once it has played them all, it stays on its last frame
        let progress = frameProgress ?? FrameProgress(loopsLeft: frameAnimationInfo.loops)
        guard !progress.finished else { return }
        frameProgress = progress
        frameAnimationGeneration += 1
        let generation = frameAnimationGeneration
        isFrameAnimationRunning = true
        let pixels = baseSize.integerPixelSize
        let ahead = AnimationFrameDecoder.aheadCount(width: pixels?.width ?? 0, height: pixels?.height ?? 0)
        // Frames in the screen's colors, so Core Animation doesn't convert each one on the main thread
        frameColorSpace = window?.colorSpace?.cgColorSpace
        let decoder = AnimationFrameDecoder(url: url, frameCount: frameAnimationInfo.count,
                                            orientation: frameOrientation, colorSpace: frameColorSpace,
                                            aheadCount: ahead)
        frameDecoder = decoder
        // The frame on screen when it stopped keeps the time it had left; frames arriving meanwhile wait for it
        if let timeLeft = heldFrameTimeLeft, timeLeft > 0 { scheduleNextFrame(after: timeLeft) }
        heldFrameTimeLeft = nil
        decoder.start(at: progress.nextIndex) { [weak self] frame in
            // Frames after stopping, switching images or closing the view are dropped
            guard let self, generation == self.frameAnimationGeneration else { return }
            self.pendingFrames.append(frame)
            // Nothing is on screen waiting for its time to end: this frame is due now
            if self.frameTimer == nil { self.showNextFrame() }
        }
    }

    /// Shows the next decoded frame, and waits for its duration before the one after.
    /// With none decoded yet, the next to arrive is shown at once
    private func showNextFrame() {
        guard isFrameAnimationRunning, !pendingFrames.isEmpty else { return }
        let frame = pendingFrames.removeFirst()
        frameDecoder?.frameShown()
        // Remember the position and count the plays
        var progress = frameProgress ?? FrameProgress()
        let shows = progress.advance(to: frame.index, frameCount: frameAnimationInfo.count)
        frameProgress = progress
        if shows {
            animatedFrame = frame.image
            shownFrameCount += 1
            needsDisplay = true
        }
        if progress.finished {
            stopAnimation()   // After the last play, it stays on the frame shown last
            return
        }
        let durations = frameAnimationInfo.durations
        scheduleNextFrame(after: durations.indices.contains(frame.index) ? durations[frame.index] : 0.1)
    }

    /// Shows the next frame once the one on screen has stayed its time
    private func scheduleNextFrame(after duration: TimeInterval) {
        let timer = makeMainTimer(interval: duration, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.frameTimer = nil
            self.showNextFrame()
        }
        // Common modes: keep playing while a scroll, a drag or a menu is tracking
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    /// Makes an animation frame ready to show: applies the EXIF orientation (ImageIO delivers frames without it)
    /// and scales it down so its long side fits the GPU's limit. Returns the frame as is when neither is needed.
    /// nonisolated: AnimationFrameDecoder calls it on its background queue
    nonisolated static func displayFrame(_ frame: CGImage, orientation: Int) -> CGImage {
        let longest = max(frame.width, frame.height)
        guard orientation != 1 || longest > maxTextureLength else { return frame }
        var image = CIImage(cgImage: frame)
        if (2...8).contains(orientation) {
            image = image.oriented(forExifOrientation: Int32(orientation))
        }
        if longest > maxTextureLength {
            let scale = CGFloat(maxTextureLength) / CGFloat(longest)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        // Keep the frame's colors (RGBA8 needs an RGB color space; others, such as gray, are drawn in sRGB)
        let colorSpace = frame.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        // Round (not integral, which can add a pixel from floating-point error) so the scaled frame stays within the limit
        let e = image.extent
        let rect = CGRect(x: e.minX.rounded(), y: e.minY.rounded(), width: e.width.rounded(), height: e.height.rounded())
        return frameContext.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colorSpace)
            ?? frame
    }

    /// The context for orienting and scaling animation frames (reused for every frame)
    nonisolated private static let frameContext = CIContext(options: [.cacheIntermediates: false])

    func stopAnimation() {
        // The frame it stopped on stays shown (playing again continues from there; a new image resets it).
        // Frames decoded ahead are dropped: playing again decodes from the next one to show
        frameAnimationGeneration += 1
        // Remember how long the frame on screen still had to stay (playing again keeps it that long)
        if isFrameAnimationRunning, let frameTimer, frameTimer.isValid {
            heldFrameTimeLeft = max(0, frameTimer.fireDate.timeIntervalSinceNow)
        }
        isFrameAnimationRunning = false
        frameTimer?.invalidate()
        frameTimer = nil
        frameDecoder?.cancel()
        frameDecoder = nil
        pendingFrames = []
    }
}
