import AppKit
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The image view that handles zooming, panning and resetting with a double-click
final class CanvasView: NSView {
    /// The image to show and its modification date. Reloads when either changes (including an overwrite with the same name)
    struct Source: Equatable {
        var url: URL?
        var modified: Date?
        /// The file identifier (inode). A file renamed or moved with its folder keeps it
        var identity: UInt64?

        /// Whether it's the same image, also when only renamed (same file identifier and modification date, and the other
        /// name no longer holds that file: it's gone, or holds another file after two names were swapped; a hard link,
        /// where both names hold the same file, is a separate image).
        /// A change only in letter case is a rename too (on the usual case-insensitive disks, the old spelling still opens the file).
        /// The file identifier becoming known (e.g. once the folder has been listed) is the same image too, but two known,
        /// different identifiers are two files, also under the same name with the same date (e.g. a copy that kept its date)
        func isSameImage(as other: Source) -> Bool {
            if self == other { return true }
            guard let url, let otherURL = other.url, modified == other.modified else { return false }
            if let identity, let otherIdentity = other.identity, identity != otherIdentity { return false }
            if url == otherURL { return true }
            guard let identity, identity == other.identity else { return false }
            if url.path.compare(otherURL.path, options: .caseInsensitive) == .orderedSame { return true }
            return ViewerModel.fileIdentifier(of: otherURL) != identity
        }
    }

    var source = Source() {
        didSet {
            guard source != oldValue else { return }
            if source.url != oldValue.url { accessibilityNameDidChange(hadImage: oldValue.url != nil) }
            // When it was only renamed, keep showing it as it is (without reloading or resetting the zoom)
            if source.isSameImage(as: oldValue), let old = oldValue.url, let new = source.url {
                if new != old {
                    renameLoaded(from: old, to: new)
                } else if source.identity != oldValue.identity {
                    // Only the file identifier became known (or unknown): keep what's loaded under it
                    let oldIdentity = oldValue.identity
                    func updated(_ key: DecodedKey) -> DecodedKey {
                        key.url == new && key.identity == oldIdentity
                            ? DecodedKey(url: new, modified: key.modified, identity: source.identity, limit: key.limit) : key
                    }
                    decodedCache = Dictionary(decodedCache.map { (updated($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
                    prefetching = Dictionary(prefetching.map { (updated($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
                }
            } else {
                loadImage()
            }
        }
    }

    /// Shows an image with its rotation. A newly loaded image takes its rotation when it appears
    /// (the image still shown while it loads keeps its own); for the same image, the rotation applies right away
    func show(_ newSource: Source, quarterTurns turns: Int) {
        if newSource.isSameImage(as: source) {
            source = newSource
            if pendingQuarterTurns != nil {
                pendingQuarterTurns = turns   // Still loading: apply it when it appears
            } else {
                quarterTurns = turns
            }
        } else {
            pendingQuarterTurns = turns
            source = newSource
        }
    }

    /// The rotation of the image being loaded (set when it appears). nil when not waiting for one
    private var pendingQuarterTurns: Int?
    private var url: URL? { source.url }

    private var image: NSImage? {
        didSet {
            if image !== oldValue {
                bitmapContents = nil
                vectorContents = nil
            }
        }
    }
    private var baseSize: CGSize = .zero

    /// The factor relative to the fit scale (1 = fit / minimum)
    private var zoomFactor: CGFloat = 1

    /// Whether the image has finished loading and is shown
    var hasImage: Bool { image != nil }
    /// The current scale (1 = actual size)
    var displayScale: CGFloat { currentScale }
    /// The factor relative to fit to window (1 = fit to window)
    var zoomLevel: CGFloat { zoomFactor }
    /// The offset of the image's center from the center of the view (points)
    var displayOffset: CGPoint { offset }

    /// Whether in the fit to window state (not zoomed in, and no zoom animation running)
    var isFittedToWindow: Bool {
        guard zoomTimer == nil, resetTimer == nil else { return false }
        return abs(zoomFactor - 1) < 1e-6
    }
    /// Whether a zoom animation is running
    var isZoomAnimating: Bool { zoomTimer != nil }
    private var offset: CGPoint = .zero
    private var lastDragPoint: CGPoint = .zero
    /// The frame currently shown for an animated image (nil if not animating frames)
    private var animatedFrame: CGImage?
    /// Whether the current image is an animated image whose frames are played (GIF, APNG, animated WebP)
    private var isFrameAnimated = false
    /// The EXIF orientation applied to each animation frame
    private var frameOrientation = 1
    /// The frame animation number. Stopping or switching images ignores frames still arriving from the previous one
    private var frameAnimationGeneration = 0
    /// Whether animation frames are being stepped through
    private var isFrameAnimationRunning = false
    /// The current image's number of frames, how many times it plays (nil to repeat forever)
    /// and how long each frame is shown (seconds)
    private var frameAnimationInfo: (count: Int, loops: Int?, durations: [Double]) = (0, nil, [])
    /// Decodes the playing animation's frames in the background. nonisolated(unsafe) so deinit can cancel it
    nonisolated(unsafe) private var frameDecoder: AnimationFrameDecoder?
    /// Shows the next frame when the current one's duration is up. nil while waiting for the next frame to be decoded
    nonisolated(unsafe) private var frameTimer: Timer?
    /// Frames decoded and waiting for their turn, in order
    private var pendingFrames: [AnimationFrameDecoder.Frame] = []
    /// How long the frame on screen still had to stay when the animation stopped (e.g. paused under the editor).
    /// Playing again keeps it that long before the next frame, so a pause doesn't cut a frame short. nil if none
    private var heldFrameTimeLeft: TimeInterval?
    /// The color space the playing animation's frames are decoded into (the window's when it started)
    private var frameColorSpace: CGColorSpace?
    /// How far the animated image has played, so it continues from there after a pause
    /// (rather than starting over with its full loop count). nil until it starts playing
    private var frameProgress: FrameProgress?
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

    /// Whether an animated image (GIF, APNG, WebP) is playing
    var isAnimating: Bool { isFrameAnimationRunning }
    /// How many animation frames have been shown since the current image was set.
    /// Lets tests check that frames keep arriving, which isAnimating alone can't show
    private(set) var shownFrameCount = 0

    /// Whether to pause animated images (e.g. while hidden under the editor).
    /// Clearing it starts playback again
    var isAnimationPaused = false {
        didSet {
            guard isAnimationPaused != oldValue else { return }
            if isAnimationPaused { stopAnimation() } else { startAnimationIfNeeded() }
        }
    }

    /// Whether the window can't be seen (minimized, hidden, fully covered by other windows or on another Space).
    /// Animated images don't play then, so they don't keep using the CPU
    private(set) var isWindowHidden = false

    /// Called when the window's visibility changes (from the occlusion notification; tests call it directly)
    func windowVisibilityChanged(isVisible: Bool) {
        guard isWindowHidden == isVisible else { return }
        isWindowHidden = !isVisible
        if isWindowHidden { stopAnimation() } else { startAnimationIfNeeded() }
    }
    nonisolated(unsafe) private var resetTimer: Timer?
    nonisolated(unsafe) private var zoomTimer: Timer?
    private var targetZoom: CGFloat = 1
    private var targetOffset: CGPoint = .zero
    private var isPanning = false
    private var notifyOnNextLayout = false
    /// The load number. If the image switches while loading in the background, the stale result is discarded
    private var loadGeneration = 0

    /// The on-screen rotation (90° steps, clockwise positive). The file isn't changed.
    /// Setting it rotates the image shown right away
    var quarterTurns: Int {
        get { shownQuarterTurns }
        set {
            pendingQuarterTurns = nil
            guard newValue != shownQuarterTurns else { return }
            shownQuarterTurns = newValue
            applyRotation()
        }
    }
    private var shownQuarterTurns = 0

    /// Called when the current scale or its possible minimum (fit) or maximum changes (for the slider)
    var onZoomStateChange: ((_ scale: CGFloat, _ minScale: CGFloat, _ maxScale: CGFloat) -> Void)?
    /// The maximum zoom (4 = 400%)
    private let maxScale: CGFloat = 4
    /// Called when the user zooms (wheel, pinch, keys, slider, double-click and so on).
    /// Not called when the scale changes from switching images or resizing the window (for the full screen zoom level display)
    var onUserZoom: (() -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // For VoiceOver: an image named after its file (each image while comparing, too)
    override func isAccessibilityElement() -> Bool { url != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { url?.lastPathComponent }

    /// Tells VoiceOver that the name changed (another image, or the image renamed), so it reads the new name
    /// rather than the one it read last. When the view starts or stops being an element (an image opened or
    /// closed), the layout changed instead
    private func accessibilityNameDidChange(hadImage: Bool) {
        let notification: NSAccessibility.Notification = hadImage == (url != nil) ? .titleChanged : .layoutChanged
        NSAccessibility.post(element: self, notification: notification)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Layers (drawn on the GPU)

    /// The layer holding the image. Zooming, moving and rotating are done with the layer's size, position and transform,
    /// and the GPU does the drawing (the CPU doesn't redraw the image, so even large images move smoothly)
    private let imageLayer = CALayer()
    /// The layer of the previous image pushed out during a slide
    private let snapshotLayer = CALayer()
    /// The layer of the previous or next image shown alongside during a swipe
    private let neighborLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUpLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpLayers()
    }

    private func setUpLayers() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay   // needsDisplay = true calls updateLayer()
        // Don't draw the zoomed image outside this view. NSView on macOS 14 and later draws overflowing content too,
        // which would overlap the neighboring image or the gap in the compare view
        clipsToBounds = true
        layer?.masksToBounds = true
        for sublayer in [snapshotLayer, neighborLayer, imageLayer] {
            sublayer.contentsGravity = .resize
            sublayer.minificationFilter = .trilinear   // Mipmaps make scaling down smooth without flicker
            sublayer.magnificationFilter = .linear
            sublayer.isHidden = true
            layer?.addSublayer(sublayer)
        }
    }

    override var wantsUpdateLayer: Bool { true }

    deinit {
        // The timers are nonisolated(unsafe), so they can be stopped in deinit (outside the main actor)
        resetTimer?.invalidate()
        zoomTimer?.invalidate()
        frameTimer?.invalidate()
        frameDecoder?.cancel()   // Otherwise its queue would wait for a place forever
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Dimensions

    /// The size at actual size (1 image pixel = 1 point). Width and height are swapped when rotated 90°/270°
    private var pointSize: CGSize {
        quarterTurns % 2 == 0 ? baseSize : CGSize(width: baseSize.height, height: baseSize.width)
    }

    private func applyRotation() {
        finishSlide()
        cancelResetAnimation()   // A double-click's reset still running would keep moving the rotated image
        cancelZoomAnimation()
        zoomFactor = 1
        offset = .zero
        needsDisplay = true
        notifyScale()
    }

    /// true during a slideshow. Zooming (wheel, pinch, keys, slider, double-click) and panning are ignored.
    /// If zoomed in when locking, returns to fit to window
    var zoomLocked = false {
        didSet {
            // When the slideshow starts or stops, choose the cursor (hand or arrow) again
            defer { if zoomLocked != oldValue { refreshCursor() } }
            guard zoomLocked, !oldValue else { return }
            zoomLocked = false      // The reset (resetZoom) itself happens before locking
            resetZoom(byUser: false)
            zoomLocked = true
        }
    }

    /// The height of what's overlaid at the top (the top toolbar on macOS 26 and later).
    /// The image fits the area without it, so Fit to Window doesn't put the image under the toolbar
    var topInset: CGFloat = 0 {
        didSet {
            guard topInset != oldValue else { return }
            insetsChanged()
        }
    }
    /// The height of what's overlaid at the bottom (the thumbnail strip and the bottom toolbar).
    /// The image fits the area without it, so Fit to Window doesn't put the image under the thumbnail strip
    var bottomInset: CGFloat = 0 {
        didSet {
            guard bottomInset != oldValue else { return }
            insetsChanged()
        }
    }
    /// The top and bottom insets actually used. They move smoothly toward topInset and bottomInset
    private var displayedTopInset: CGFloat = 0
    private var displayedInset: CGFloat = 0
    private var insetTimer: Timer?

    /// The area to show the image in (without the top and bottom insets; isFlipped, so the top is y = 0)
    private var imageArea: CGRect {
        CGRect(x: 0, y: displayedTopInset, width: bounds.width,
               height: max(0, bounds.height - displayedTopInset - displayedInset))
    }

    /// When the insets change: smoothly if shown on screen with an image, otherwise immediately
    /// (so the image doesn't appear to move right after the window opens)
    private func insetsChanged() {
        // While entering or leaving full screen, change them immediately. Animating them
        // makes the image appear to grow (or shrink) again after the transition finishes
        guard window != nil, image != nil, !isChangingFullScreen else {
            insetTimer?.invalidate()
            insetTimer = nil
            displayedTopInset = topInset
            displayedInset = bottomInset
            needsDisplay = true
            return
        }
        animateInset()
    }

    private func animateInset() {
        insetTimer?.invalidate()
        let startTop = displayedTopInset
        let endTop = topInset
        let start = displayedInset
        let end = bottomInset
        let duration: TimeInterval = 0.2
        let began = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / duration)
            let eased = t * t * (3 - 2 * t)   // Ease in and out
            self.displayedTopInset = startTop + (endTop - startTop) * eased
            self.displayedInset = start + (end - start) * eased
            self.clampZoomToMaximum()
            self.clampOffset()
            self.needsDisplay = true
            if t >= 1 {
                timer.invalidate()
                self.insetTimer = nil
                self.notifyScale()   // The fit scale changed, so update the zoom level display
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        insetTimer = timer
    }

    /// The scale that fits the window (the area without the bottom inset), but no larger than actual size
    private var fitScale: CGFloat {
        Self.fitScale(imageSize: pointSize, area: imageArea.size)
    }

    /// The scale when fitted to the window (no larger than actual size)
    nonisolated static func fitScale(imageSize size: CGSize, area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return 1 }
        return min(1, min(area.width / size.width, area.height / size.height))
    }

    private var currentScale: CGFloat { fitScale * zoomFactor }

    private var imageRect: CGRect {
        let s = currentScale
        let w = pointSize.width * s
        let h = pointSize.height * s
        let area = imageArea
        return CGRect(x: area.midX - w / 2 + offset.x,
                      y: area.midY - h / 2 + offset.y,
                      width: w, height: h)
    }

    // MARK: - Loading

    /// Loads the image in the background. The previous image stays shown until it's loaded (no black screen in between, e.g. in a slideshow)
    /// Whether the current image was loaded scaled down to fit the screen (the original size is in baseSize)
    private(set) var isReducedImage = false
    /// The long side, in pixels, of the image loaded scaled down
    private var loadedPixelLength: CGFloat = 0
    /// Whether reloading at the original size has started (only once per image)
    private var fullResolutionRequested = false
    /// The load number that started showing the image (to tell whether a RAW preview was shown first)
    private var displayedGeneration = 0
    /// Whether the preview embedded in a RAW file is being shown until development finishes
    private var showingRawPreview = false

    /// The size limit for the first load (the screen's long side in pixels).
    /// Even huge images, over 100 megapixels, are normally decoded only at a size that fits the screen
    private var displayPixelLimit: Int {
        let screen = window?.screen ?? NSScreen.main
        let size = screen?.frame.size ?? CGSize(width: 2560, height: 1440)
        let scale = screen?.backingScaleFactor ?? 2
        return Int(max(size.width, size.height) * scale)
    }

    /// The loading started for the shown image (decoding, the RAW preview and the full-size image).
    /// Cancelled when moving to another image, so decoding that's still waiting its turn doesn't run
    private var loadTasks: [Task<Void, Never>] = []

    private func loadImage() {
        loadGeneration += 1
        let generation = loadGeneration
        // Stop loading the previous image. Holding a key to step through images would otherwise queue up
        // a decode for every image passed, and the image finally stopped at would wait behind them
        loadTasks.forEach { $0.cancel() }
        loadTasks = []
        cancelUnwantedPrefetches()
        guard let url else {
            displayedGeneration = generation
            apply(nil)
            return
        }
        let limit = displayPixelLimit
        let key = DecodedKey(url: url, modified: source.modified, identity: source.identity, limit: limit)
        // If it's already loaded (prefetched as a neighbor), show it right away
        if let cached = decodedCache[key] {
            displayedGeneration = generation
            apply(cached)
            prefetchNeighbors()
            return
        }
        // RAW takes time to develop, so show the embedded preview (the JPEG made by the camera) first,
        // and replace it when development finishes
        if ViewerModel.rawExtensions.contains(url.pathExtension.lowercased()) {
            loadTasks.append(Task { [weak self] in
                let preview = await CanvasView.inBackground(priority: .medium) {
                    CanvasView.decodeRawPreview(at: url, maxPixel: limit)
                }
                // If development finished first, don't use the preview
                guard let self, generation == self.loadGeneration,
                      self.displayedGeneration != generation, let preview else { return }
                self.displayedGeneration = generation
                self.apply(preview, isRawPreview: true)
            })
        }
        // ImageIO may wait on its internal .default work while decoding.
        // A higher priority here would cause priority inversion, so use the same .medium (equivalent to .default)
        // If it's still being prefetched (moved to a neighbor right away), wait for that instead of loading it twice
        let prefetched = prefetching[key]
        loadTasks.append(Task { [weak self] in
            let decoded: DecodedImage?
            if let prefetched {
                decoded = await prefetched.value
            } else {
                decoded = await CanvasView.decodeInBackground(at: url, maxPixel: limit, priority: .medium)
            }
            guard let self, generation == self.loadGeneration else { return }
            if let decoded { self.decodedCache[key] = decoded }   // So it can be shown right away when coming back too
            if self.displayedGeneration == generation {
                // If a RAW preview is shown, replace it with the developed image, keeping the scale and position
                // (don't replace it if zoomed in and the full-size image has already arrived)
                if self.showingRawPreview, let decoded { self.replaceRawPreview(with: decoded) }
            } else {
                self.displayedGeneration = generation
                self.apply(decoded)
            }
            self.prefetchNeighbors()
        })
    }

    /// When the shown image was renamed (or its folder moved): keeps it, and moves what's loaded to the new name
    private func renameLoaded(from old: URL, to new: URL) {
        // If it's still loading, load it again from the new name (the old name may no longer open).
        // The same if loading from the old name failed (e.g. moved to it before the folder was reread), so it isn't left blank
        guard displayedGeneration == loadGeneration, image != nil else {
            loadImage()
            return
        }
        func renamed(_ key: DecodedKey) -> DecodedKey {
            key.url == old ? DecodedKey(url: new, modified: key.modified, identity: source.identity, limit: key.limit) : key
        }
        // What was loaded under the new name belongs to the file it replaced (renamed over it), so drop it first
        decodedCache = decodedCache.filter { $0.key.url != new }
        prefetching.filter { $0.key.url == new }.forEach { $0.value.cancel() }
        prefetching = prefetching.filter { $0.key.url != new }
        decodedCache = Dictionary(decodedCache.map { (renamed($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        prefetching = Dictionary(prefetching.map { (renamed($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        // The neighbors may have new names too (e.g. the folder was renamed), so prefetch them under those
        prefetchNeighbors()
        // A playing animation's frames are read from the old name, which may no longer open: continue from the frame
        // on screen, reading the new name
        if isFrameAnimationRunning { startAnimationIfNeeded() }
        // A RAW file showing its embedded preview: its development is still reading the old name, so develop it again
        // from the new name, keeping the preview shown (and its scale and position) until then
        if showingRawPreview {
            loadTasks.forEach { $0.cancel() }
            loadTasks = []
            // A full-size load for zooming in is among those stopped: let it be requested again
            // (once the development arrives, it's requested again if still zoomed in that far)
            fullResolutionRequested = false
            let generation = loadGeneration
            let limit = displayPixelLimit
            let key = DecodedKey(url: new, modified: source.modified, identity: source.identity, limit: limit)
            loadTasks.append(Task { [weak self] in
                let decoded = await CanvasView.decodeInBackground(at: new, maxPixel: limit, priority: .medium)
                guard let self, generation == self.loadGeneration, let decoded else { return }
                self.decodedCache[key] = decoded
                if self.showingRawPreview { self.replaceRawPreview(with: decoded) }
            })
            return
        }
        // The original size being loaded for zooming in is read from the old name too (and wouldn't be requested again
        // if that fails), so request it again from the new name
        if fullResolutionRequested, isReducedImage {
            fullResolutionRequested = false
            loadFullResolutionIfNeeded()
        }
    }

    /// Reports the current scale to onZoomStateChange (e.g. when this image becomes the compare view's first image)
    func reportZoomState() {
        notifyScale()
    }

    /// Replaces the RAW preview with the developed image (keeping the scale and position)
    private func replaceRawPreview(with decoded: DecodedImage) {
        showingRawPreview = false
        image = decoded.image
        bitmapContents = decoded.cgImage
        isReducedImage = decoded.isReduced
        loadedPixelLength = decoded.loadedPixelLength
        needsDisplay = true
        // If zoomed in while the preview was shown, reload at the original size if needed
        loadFullResolutionIfNeeded()
    }

    /// - Parameter isRawPreview: Whether it's a RAW file's embedded preview (set before the scale is reported,
    ///   so the full-size image isn't loaded while the development at screen size is still coming)
    private func apply(_ decoded: DecodedImage?, isRawPreview: Bool = false) {
        showingRawPreview = isRawPreview
        isReducedImage = decoded?.isReduced ?? false
        loadedPixelLength = decoded?.loadedPixelLength ?? 0
        fullResolutionRequested = false
        stopAnimation()
        cancelResetAnimation()
        cancelZoomAnimation()
        zoomFactor = 1
        offset = .zero
        // The new image's rotation (set along with the image, so the previous image isn't shown turned)
        if let turns = pendingQuarterTurns {
            pendingQuarterTurns = nil
            shownQuarterTurns = turns
        }
        isFrameAnimated = decoded?.isAnimated ?? false
        frameOrientation = decoded?.frameOrientation ?? 1
        // A new image: show its first frame and play it from the start
        frameAnimationInfo = (decoded?.frameCount ?? 0, decoded?.loopCount, decoded?.frameDurations ?? [])
        frameProgress = nil
        heldFrameTimeLeft = nil
        animatedFrame = nil
        shownFrameCount = 0
        image = decoded?.image
        bitmapContents = decoded?.cgImage   // Put an image read with ImageIO on the layer as is
        baseSize = decoded?.size ?? .zero
        // Compare view: don't tell the other images that loading reset the zoom and position.
        // If the other images are zoomed in, match them (so an image that took long to load looks the same)
        lastReportedView = (zoomFactor, .zero)
        syncedRequest = nil
        if let state = syncedViewState?(), bounds.width > 0, bounds.height > 0 {
            applySyncedView(zoomFactor: state.zoomFactor, relativeOffset: state.relativeOffset)
        }
        startAnimationIfNeeded()
        resetSwipe()        // Reset the position moved by a swipe for the new image
        startPendingSlide()
        needsDisplay = true
        refreshCursor()   // Switch between the hand and the arrow when an image appears or disappears
        if image != nil {
            notifyScale()
        } else {
            // If it couldn't be read, reset the zoom level display to 100% (don't keep the previous image's value)
            onZoomStateChange?(1, 1, maxScale)
        }
    }

    /// A loaded image
    /// A loaded image. Not changed after it's made, so it can be passed across threads (@unchecked Sendable)
    struct DecodedImage: @unchecked Sendable {
        let image: NSImage
        /// The image read with ImageIO (put on the layer as is). nil for images read with NSImage
        var cgImage: CGImage? = nil
        /// The original image's actual size (pixels, with the EXIF orientation applied). Scales are calculated with this size
        let size: CGSize
        /// Whether it was loaded scaled down to fit the screen
        let isReduced: Bool
        /// The long side, in pixels, of the image actually loaded
        let loadedPixelLength: CGFloat
        /// Whether it's an animated image whose frames ImageIO steps through (GIF, APNG, animated WebP)
        var isAnimated = false
        /// The EXIF orientation (1 to 8). ImageIO delivers animation frames without it, so it's applied to each frame
        var frameOrientation = 1
        /// For an animated image: the number of frames, how many times the file plays (nil to repeat forever)
        /// and how long each frame is shown (seconds)
        var frameCount = 0
        var loopCount: Int?
        var frameDurations: [Double] = []
    }

    /// Loads an image and returns the image for display and its actual size (pixels)
    ///
    /// Photos are read with ImageIO with the EXIF orientation applied (so portrait photos aren't stretched).
    /// With maxPixel, an image larger than that is read scaled down so its long side is that size.
    /// GIF (its first frame; an animated one is played with ImageIO, like APNG), SVG (ImageIO can't handle it)
    /// and ICO/ICNS (NSImage picks the best of several sizes) are read with NSImage (not scaled down)
    nonisolated static func decodeImage(at url: URL, maxPixel: Int? = nil) -> DecodedImage? {
        let ext = url.pathExtension.lowercased()
        if !ImageFormat.decodedWithNSImage.contains(ext),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           // An animated GIF without a .gif extension is read with NSImage too, so it plays the same way as other GIFs
           !isAnimatedGIF(source),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
            // The width and height with the EXIF orientation applied (as displayed) are the actual size
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            let oriented = ImageSize.oriented(width: w, height: h, orientation: orientation)
            let fullSize = CGSize(width: oriented.width, height: oriented.height)
            let fullLength = max(w, h)
            let length = min(fullLength, maxPixel ?? fullLength)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,   // From the full image, not the embedded small one
                kCGImageSourceCreateThumbnailWithTransform: true,     // Apply the EXIF orientation
                kCGImageSourceThumbnailMaxPixelSize: length,          // The original size, or one that fits the screen
                kCGImageSourceShouldCacheImmediately: true            // Decode here (in the background), not when drawing
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let loaded = CGSize(width: cg.width, height: cg.height)
                let reduced = length < fullLength
                // Frames of images rotated by EXIF or too large for the GPU are oriented and scaled down as they arrive
                let animated = hasAnimationFrames(source)
                return DecodedImage(image: NSImage(cgImage: cg, size: loaded),
                                    cgImage: cg,
                                    size: reduced ? fullSize : loaded,
                                    isReduced: reduced,
                                    loadedPixelLength: max(loaded.width, loaded.height),
                                    isAnimated: animated,
                                    frameOrientation: (1...8).contains(orientation) ? orientation : 1,
                                    frameCount: animated ? CGImageSourceGetCount(source) : 0,
                                    loopCount: animated ? animationLoopCount(source) : nil,
                                    frameDurations: animated ? AnimationFrameDecoder.frameDurations(source) : [])
            }
        }
        guard let img = NSImage(contentsOf: url) else { return nil }
        // Use the pixel size as the actual size (the point size for vector images and the like).
        // A size that can't be read (a broken SVG's infinite or zero size) can't be shown
        guard let pixels = ImageSize.representationsSize(of: img) else { return nil }
        let size = CGSize(width: pixels.width, height: pixels.height)
        var decoded = DecodedImage(image: img, size: size, isReduced: false,
                                   loadedPixelLength: max(size.width, size.height))
        // An animated GIF (whatever its extension) is played like APNG, its frames decoded in the background
        // (AnimationFrameDecoder). It repeats forever, as before, whatever the file says (loopCount stays nil)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), isAnimatedGIF(source) {
            decoded.isAnimated = true
            decoded.frameCount = CGImageSourceGetCount(source)
            decoded.frameDurations = AnimationFrameDecoder.frameDurations(source)
        }
        return decoded
    }

    /// Loads the preview embedded in a RAW file (the JPEG made by the camera). Much faster than developing.
    /// nil if it isn't RAW, the preview is too small (blurry), or its aspect ratio differs from the original (cropped).
    /// The actual size is the original RAW's, treated as loaded scaled down (zooming in reloads at the original size)
    nonisolated static func decodeRawPreview(at url: URL, maxPixel: Int) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              type.conforms(to: .rawImage),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        let oriented = ImageSize.oriented(width: w, height: h,
                                          orientation: props[kCGImagePropertyOrientation] as? Int ?? 1)
        let fullSize = CGSize(width: oriented.width, height: oriented.height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,   // Use the embedded preview without developing
            kCGImageSourceCreateThumbnailWithTransform: true,       // Apply the EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel, max(w, h)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let loadedLength = max(cg.width, cg.height)
        // If only a small thumbnail for lists is embedded, don't use it (it would be stretched and blurry)
        guard loadedLength >= min(rawPreviewMinimumLength, maxPixel) else { return nil }
        // Whether the aspect ratio is nearly the same as the original (a preview cropped by a camera setting would look distorted)
        let previewRatio = CGFloat(cg.width) / CGFloat(cg.height)
        let fullRatio = fullSize.width / fullSize.height
        guard abs(previewRatio / fullRatio - 1) < 0.02 else { return nil }
        return DecodedImage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)),
                            cgImage: cg,
                            size: fullSize,
                            isReduced: true,
                            loadedPixelLength: CGFloat(loadedLength))
    }

    /// The minimum long side, in pixels, of an image used as a RAW preview
    nonisolated static let rawPreviewMinimumLength = 1024

    /// When zoomed in so far that the scaled-down image lacks detail, reloads at the original size.
    /// Meanwhile, the scaled-down image is shown stretched (keeping the scale and position)
    private func loadFullResolutionIfNeeded() {
        // Animated APNG and WebP show the full-size frames from ImageIO, so don't reload
        guard isReducedImage, !isFrameAnimated, !fullResolutionRequested, let url, image != nil,
              // Only for the image shown (not one still loading after moving to another image)
              displayedGeneration == loadGeneration else { return }
        let backing = backingScale
        // The long side of the image as shown on screen at the current scale (screen pixels)
        let fullLength = max(baseSize.width, baseSize.height)
        let shownLength = fullLength * currentScale * backing
        // While a RAW preview is shown, the development at screen size is on its way; load the full size only beyond that
        let coming = showingRawPreview ? max(loadedPixelLength, min(CGFloat(displayPixelLimit), fullLength)) : loadedPixelLength
        guard shownLength > coming * 1.05,
              loadedPixelLength < CGFloat(Self.maxTextureLength) else { return }
        fullResolutionRequested = true
        let generation = loadGeneration
        // Only one at a time (when requested again after a rename, the one reading the old name stops)
        fullResolutionTask?.cancel()
        // ImageIO may wait on its internal .default work while decoding.
        // A higher priority here would cause priority inversion, so use the same .medium (equivalent to .default)
        let task = Task { [weak self] in
            // Up to the size the GPU can handle (16384 pixels on the long side)
            let decoded = await CanvasView.decodeInBackground(at: url, maxPixel: CanvasView.maxTextureLength,
                                                              priority: .medium)
            guard let self, generation == self.loadGeneration, let decoded else { return }
            self.showingRawPreview = false   // Once the full-size image has arrived, don't replace it with a development result that arrives later
            self.image = decoded.image
            self.bitmapContents = decoded.cgImage
            self.isReducedImage = false
            self.loadedPixelLength = decoded.loadedPixelLength
            self.needsDisplay = true
        }
        fullResolutionTask = task
        loadTasks.append(task)
    }
    /// The loading at the original size for zooming in (nil if none was started)
    private var fullResolutionTask: Task<Void, Never>?

    /// The largest image the GPU can handle at once (long side in pixels)
    nonisolated private static let maxTextureLength = 16384

    /// Loads an image in the background (so the main thread isn't blocked).
    /// ImageIO may wait on its internal .default work while decoding, so the priority is .medium (equivalent to .default) or lower
    nonisolated private static func decodeInBackground(at url: URL, maxPixel: Int?,
                                                       priority: TaskPriority) async -> DecodedImage? {
        await inBackground(priority: priority) { decodeImage(at: url, maxPixel: maxPixel) }
    }

    /// Runs work on a background thread. If the caller is cancelled before the work starts, it doesn't run (returns nil).
    /// Work already running finishes (ImageIO can't be stopped midway), but its result is discarded by the caller
    nonisolated private static func inBackground<T: Sendable>(priority: TaskPriority,
                                                              _ work: @escaping @Sendable () -> T?) async -> T? {
        let task = Task.detached(priority: priority) { () -> T? in
            Task.isCancelled ? nil : work()
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Reports the current scale and its minimum and maximum (for the zoom level field and the slider)
    private func notifyScale() {
        guard image != nil, bounds.width > 0, bounds.height > 0 else {
            notifyOnNextLayout = true   // If not laid out yet, report once the size is set
            return
        }
        let fit = fitScale
        onZoomStateChange?(currentScale, fit, max(fit, maxScale))
        loadFullResolutionIfNeeded()
    }

    // MARK: - Animated images (GIF, APNG, WebP)

    private func startAnimationIfNeeded() {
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

    // MARK: - Zoom and pan

    /// Zooms. With animated true, moves smoothly toward the target
    /// (repeated calls accumulate the target and follow from the current display)
    func zoom(by factor: CGFloat, anchor: CGPoint? = nil, animated: Bool = true) {
        guard !zoomLocked, image != nil, pointSize.width > 0 else { return }
        onUserZoom?()   // Show the zoom level even when it can't zoom further
        finishSlide()   // If in the middle of a slide, finish it before zooming
        cancelResetAnimation()
        let area = imageArea
        let anchor = anchor ?? CGPoint(x: area.midX, y: area.midY)
        let fit = fitScale
        let animating = zoomTimer != nil
        let baseZoom = animating ? targetZoom : zoomFactor
        let baseOffset = animating ? targetOffset : offset

        // Lower limit = fit (window or actual size), upper limit = the absolute scale maxScale
        let newZoom = min(max(baseZoom * factor, 1), max(1, maxScale / fit))
        let ratio = newZoom / baseZoom
        let center = CGPoint(x: area.midX + baseOffset.x, y: area.midY + baseOffset.y)
        let newCenter = CGPoint(x: anchor.x - (anchor.x - center.x) * ratio,
                                y: anchor.y - (anchor.y - center.y) * ratio)
        let newOffset = clamped(CGPoint(x: newCenter.x - area.midX, y: newCenter.y - area.midY),
                                scale: fit * newZoom)

        if animated {
            targetZoom = newZoom
            targetOffset = newOffset
            startZoomAnimation()
        } else {
            cancelZoomAnimation()
            zoomFactor = newZoom
            offset = newOffset
            needsDisplay = true
            notifyScale()
        }
    }

    /// The time of the previous frame of the zoom animation
    private var zoomAnimationLastTime: TimeInterval = 0

    private func startZoomAnimation() {
        guard zoomTimer == nil else { return }
        zoomAnimationLastTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(now - self.zoomAnimationLastTime, 0.05)
            self.zoomAnimationLastTime = now
            let k = CGFloat(1 - exp(-dt / 0.06))      // Exponential following with a 60ms time constant
            // If the area changed meanwhile (e.g. the thumbnail strip was hidden or the window resized), keep the target
            // within the new bounds too. Otherwise the position, held within the bounds, never reaches it and this never ends
            self.targetOffset = self.clamped(self.targetOffset, scale: self.fitScale * self.targetZoom)
            // Interpolate the factor in log space (zooming in and out feel equally fast)
            self.zoomFactor = exp(log(self.zoomFactor) + (log(self.targetZoom) - log(self.zoomFactor)) * k)
            self.offset.x += (self.targetOffset.x - self.offset.x) * k
            self.offset.y += (self.targetOffset.y - self.offset.y) * k
            self.clampOffset()
            self.needsDisplay = true
            self.notifyScale()

            let done = abs(log(self.targetZoom / self.zoomFactor)) < 0.002
                && abs(self.targetOffset.x - self.offset.x) < 0.3
                && abs(self.targetOffset.y - self.offset.y) < 0.3
            if done {
                self.zoomFactor = self.targetZoom
                self.offset = self.targetOffset
                self.cancelZoomAnimation()
                self.needsDisplay = true
                self.notifyScale()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        zoomTimer = timer
    }

    /// Stops the zoom animation in progress where it is
    private func cancelZoomAnimation() {
        zoomTimer?.invalidate()
        zoomTimer = nil
    }

    /// Shows at actual size (1:1 = 100%), keeping the current center
    func actualSize() {
        guard image != nil else { return }
        let baseZoom = zoomTimer != nil ? targetZoom : zoomFactor
        let scale = fitScale * baseZoom
        guard scale > 0 else { return }
        zoom(by: 1 / scale)
    }

    /// Sets the scale directly (for the slider), keeping the center, without animation
    func setScale(_ scale: CGFloat) {
        guard image != nil else { return }
        let base = fitScale * (zoomTimer != nil ? targetZoom : zoomFactor)
        guard base > 0, scale > 0 else { return }
        zoom(by: scale / base, animated: false)
    }

    /// Resets to fit (animated by default)
    /// - Parameter byUser: Whether it's the user's action (false when the app resets it, e.g. when starting a slideshow)
    func resetZoom(animated: Bool = true, byUser: Bool = true) {
        guard !zoomLocked else { return }
        if byUser { onUserZoom?() }
        finishSlide()
        cancelResetAnimation()
        cancelZoomAnimation()
        let startZoom = zoomFactor
        let startOffset = offset
        guard startZoom != 1 || startOffset != .zero else { return }

        guard animated else {
            zoomFactor = 1
            offset = .zero
            needsDisplay = true
            notifyScale()
            return
        }

        let duration: TimeInterval = 0.25
        let startTime = ProcessInfo.processInfo.systemUptime
        let timer = makeMainTimer(interval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - startTime) / duration)
            let eased = 1 - pow(1 - progress, 3)                       // ease-out
            // Interpolating the factor in log space makes zooming in and out look evenly paced
            self.zoomFactor = exp(log(startZoom) * (1 - eased))
            self.offset = CGPoint(x: startOffset.x * (1 - eased), y: startOffset.y * (1 - eased))
            self.needsDisplay = true
            self.notifyScale()
            if progress >= 1 {
                self.zoomFactor = 1
                self.offset = .zero
                self.cancelResetAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resetTimer = timer
    }

    private func cancelResetAnimation() {
        resetTimer?.invalidate()
        resetTimer = nil
    }

    // MARK: - Cursor

    // Always the hand cursor while an image is shown

    /// The tracking area for choosing the cursor
    ///
    /// Previously the hand came from a cursor rect (resetCursorRects), but passing over SwiftUI buttons overlaid on the image
    /// (the Previous and Next buttons) reset it to the arrow, and it sometimes didn't turn back into the hand over the image,
    /// since cursor rects only apply on entering the area. So the cursor is chosen again on every pointer move
    private var cursorTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateCursor(at: event.locationInWindow)
    }

    /// Chooses the cursor again for the current pointer position (when the image changes or a drag ends)
    private func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        updateCursor(at: window.mouseLocationOutsideOfEventStream)
    }

    /// If the pointer is over the image area (not covered by other buttons), chooses the cursor.
    /// The hand if there's an image, otherwise (and during a slideshow) the arrow. Does nothing over buttons and the like
    private func updateCursor(at locationInWindow: NSPoint) {
        guard !isPanning, isDirectlyUnderPointer(locationInWindow) else { return }
        if image != nil, !zoomLocked {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// Whether this view (or one inside it) is topmost at that point. false if SwiftUI buttons or the like are on top
    private func isDirectlyUnderPointer(_ locationInWindow: NSPoint) -> Bool {
        guard let contentView = window?.contentView else { return false }
        let point = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
        var view = contentView.hitTest(point)
        while let current = view {
            if current === self { return true }
            view = current.superview
        }
        return false
    }

    /// Panning for the keyboard. The amount in view coordinates (positive dx moves the image right, positive dy moves it down)
    func pan(dx: CGFloat, dy: CGFloat) {
        guard !zoomLocked, image != nil else { return }
        finishSlide()
        cancelResetAnimation()
        cancelZoomAnimation()
        offset.x += dx
        offset.y += dy
        clampOffset()
        needsDisplay = true
    }

    /// Widening the window enlarges the fit scale, so the same factor can exceed the maximum scale (400%); keep it within
    private func clampZoomToMaximum() {
        let fit = fitScale
        guard fit > 0 else { return }
        let limit = max(1, maxScale / fit)
        if zoomFactor > limit { zoomFactor = limit }
        if targetZoom > limit { targetZoom = limit }
    }

    /// The offset at the given scale, kept within the window's bounds
    private func clamped(_ o: CGPoint, scale s: CGFloat) -> CGPoint {
        let area = imageArea
        let maxX = max(0, (pointSize.width * s - area.width) / 2)
        let maxY = max(0, (pointSize.height * s - area.height) / 2)
        return CGPoint(x: min(max(o.x, -maxX), maxX), y: min(max(o.y, -maxY), maxY))
    }

    /// Panning stops at the window's bounds (the image's edges don't come inside the window)
    private func clampOffset() {
        let s = currentScale
        let area = imageArea
        let maxX = max(0, (pointSize.width * s - area.width) / 2)
        let maxY = max(0, (pointSize.height * s - area.height) / 2)
        offset.x = min(max(offset.x, -maxX), maxX)
        offset.y = min(max(offset.y, -maxY), maxY)
    }

    // MARK: - Drawing (placing the layers)

    /// A bitmap image, in the form put on the layer (CGImage)
    private var bitmapContents: CGImage?
    /// A vector image such as SVG drawn at the displayed size (redrawn when the size changes)
    private var vectorContents: (image: CGImage, pixelSize: CGSize)?
    /// Whether the size stopped changing, so the SVG is drawn at the new size
    private var isVectorSizeSettled = false
    private var vectorRedrawWork: DispatchWorkItem?

    /// Draws the SVG at the current size once the size stops changing for a moment
    private func scheduleVectorRedraw() {
        vectorRedrawWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isVectorSizeSettled = true
                self.needsDisplay = true
            }
        }
        vectorRedrawWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Whether it's a vector image (SVG, PDF; redrawn at the zoomed size so it stays sharp)
    private var isVectorImage: Bool {
        guard let image else { return false }
        return image.representations.contains {
            $0 is NSPDFImageRep || String(describing: type(of: $0)).contains("SVG")
        }
    }

    /// The image to put on the layer (matching the displayed pixelSize; bitmaps are the same at any size)
    private func layerContents(pixelSize: CGSize) -> CGImage? {
        guard let image else { return nil }
        // For an animated image, put the current frame from ImageIO
        if let animatedFrame { return animatedFrame }
        if let bitmapContents { return bitmapContents }
        if isVectorImage {
            let longest = CGFloat(Self.maxTextureLength)
            var size = CGSize(width: max(1, pixelSize.width.rounded()), height: max(1, pixelSize.height.rounded()))
            if max(size.width, size.height) > longest {
                let ratio = longest / max(size.width, size.height)
                size = CGSize(width: (size.width * ratio).rounded(), height: (size.height * ratio).rounded())
            }
            if let cached = vectorContents {
                if cached.pixelSize == size { return cached.image }
                // While the size keeps changing (zooming, pinching, resizing the window), stretch the last drawing
                // and draw it again once the size settles: drawing the whole SVG for every frame is far too slow
                if !isVectorSizeSettled {
                    scheduleVectorRedraw()
                    return cached.image
                }
            }
            isVectorSizeSettled = false
            var rect = CGRect(origin: .zero, size: size)
            guard let rendered = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
            vectorContents = (rendered, size)
            return rendered
        }
        // For ICO, ICNS and the like, let it pick the largest image
        var rect = CGRect(origin: .zero, size: baseSize)
        bitmapContents = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        return bitmapContents
    }

    /// Whether the layer's y axis points down like the view's (to match the rotation direction)
    private var isLayerGeometryFlipped: Bool {
        convertToLayer(CGPoint(x: 0, y: 1)).y > convertToLayer(CGPoint.zero).y
    }

    /// Places the image in rect (the bounds after rotating) in view coordinates, rotated clockwise by quarterTurns
    private func place(_ target: CALayer, contents: CGImage?, in rect: CGRect, quarterTurns turns: Int) {
        let turns = ((turns % 4) + 4) % 4
        let unrotated = turns % 2 == 0 ? rect.size : CGSize(width: rect.height, height: rect.width)
        target.contents = contents
        target.bounds = CGRect(origin: .zero, size: unrotated)
        target.position = convertToLayer(CGPoint(x: rect.midX, y: rect.midY))
        let degrees = CGFloat(turns) * 90 * (isLayerGeometryFlipped ? 1 : -1)
        target.setAffineTransform(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        target.isHidden = contents == nil
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)   // Disable the layer's implicit animations (movement is added here)
        defer { CATransaction.commit() }

        var background = NSColor.windowBackgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor.windowBackgroundColor.cgColor
        }
        layer?.backgroundColor = background

        let width = bounds.width
        var imageShift: CGFloat = 0
        imageLayer.opacity = 1
        snapshotLayer.opacity = 1
        if let snapshot = slideSnapshot {
            snapshotLayer.contents = snapshot.contents
            snapshotLayer.bounds = snapshot.bounds
            snapshotLayer.position = snapshot.position
            snapshotLayer.setAffineTransform(snapshot.transform)
            snapshotLayer.magnificationFilter = snapshot.magnification
            snapshotLayer.isHidden = snapshot.contents == nil
            let progress = slideEasedProgress
            if slideStyle == .crossfade {
                // During a crossfade: fade the previous image out in place while fading the new one in
                snapshotLayer.opacity = Float(1 - progress)
                imageLayer.opacity = Float(progress)
            } else {
                // During a slide: push the previous image out while bringing the new one in from the other side
                let moved = width * progress * slideDirection
                // Convert the horizontal shift to layer coordinates (the x axis points the same way as the view's)
                snapshotLayer.position.x -= moved
                imageShift = width * slideDirection - moved
            }
        } else if !snapshotLayer.isHidden {
            snapshotLayer.isHidden = true
            snapshotLayer.contents = nil
        }

        // During a swipe: move the current image with the fingers, and show the previous or next image in the space left
        if slideSnapshot == nil, swipeOffset != 0 {
            imageShift = swipeOffset
            placeNeighborLayer()
        } else if !neighborLayer.isHidden {
            neighborLayer.isHidden = true
            neighborLayer.contents = nil
        }

        placeImageLayer(shift: imageShift)
        reportViewChangeIfNeeded()
    }

    /// Places the current image's layer at the current scale, position and orientation (shifted sideways by shift)
    private func placeImageLayer(shift: CGFloat) {
        guard image != nil, pointSize.width > 0 else {
            imageLayer.isHidden = true
            imageLayer.contents = nil
            return
        }
        let rect = imageRect.offsetBy(dx: shift, dy: 0)
        let backing = backingScale
        let unrotated = CGSize(width: baseSize.width * currentScale, height: baseSize.height * currentScale)
        let contents = layerContents(pixelSize: CGSize(width: unrotated.width * backing,
                                                       height: unrotated.height * backing))
        // At large zooms beyond 400%, show pixel edges sharply
        imageLayer.magnificationFilter = currentScale > 4 ? .nearest : .linear
        place(imageLayer, contents: contents, in: rect, quarterTurns: quarterTurns)
    }

    /// The current image layer's appearance (used as the previous image pushed out by a slide), shifted sideways by shift
    private func imageLayerSnapshot() -> LayerSnapshot? {
        guard image != nil, pointSize.width > 0 else { return nil }
        let saved = (imageLayer.contents, imageLayer.bounds, imageLayer.position,
                     imageLayer.affineTransform(), imageLayer.magnificationFilter, imageLayer.isHidden)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeImageLayer(shift: 0)
        let snapshot = LayerSnapshot(contents: imageLayer.contents, bounds: imageLayer.bounds,
                                     position: imageLayer.position, transform: imageLayer.affineTransform(),
                                     magnification: imageLayer.magnificationFilter)
        // Don't change what's on screen until the next updateLayer()
        imageLayer.contents = saved.0
        imageLayer.bounds = saved.1
        imageLayer.position = saved.2
        imageLayer.setAffineTransform(saved.3)
        imageLayer.magnificationFilter = saved.4
        imageLayer.isHidden = saved.5
        CATransaction.commit()
        return snapshot
    }

    /// A copy of a layer's appearance (the previous image pushed out by a slide)
    private struct LayerSnapshot {
        let contents: Any?
        let bounds: CGRect
        let position: CGPoint
        let transform: CGAffineTransform
        let magnification: CALayerContentsFilter
    }

    // MARK: - Trackpad swipes to the previous or next image

    /// The image a swipe can move to (1 = next, -1 = previous). nil if there's none or it can't move (during a slideshow)
    var swipeNeighbor: ((Int) -> (url: URL, modified: Date?, identity: UInt64?, quarterTurns: Int)?)?
    /// Called when a swipe decides to move to the previous or next image (1 = next, -1 = previous). true if it moved
    var onSwipeCommit: ((Int) -> Bool)?

    /// The screen's horizontal direction. -1 in right-to-left languages (such as Arabic), where the next image is on the left
    private var layoutSign: Int {
        userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
    }

    /// Whether one two-finger gesture is treated as zooming or as a swipe
    private enum ScrollGestureMode { case undecided, zoom, swipe }
    private var scrollGestureMode: ScrollGestureMode = .zoom
    /// The total movement before deciding which it is
    private var gestureTravel = CGSize.zero
    /// How far the swipe has moved the image sideways (points, positive to the right)
    private var swipeOffset: CGFloat = 0
    /// The swipe's recent speed (points per second, positive to the right)
    private var swipeVelocity: CGFloat = 0
    private var lastSwipeTime: TimeInterval = 0
    /// Ignores the momentum scrolling that continues after lifting the fingers from a swipe (it isn't zooming)
    private var ignoresMomentum = false
    /// The animation returning to the original position after a cancelled swipe
    private var swipeSettleTimer: Timer?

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
    private var neighborPreviews: [Int: NeighborPreview] = [:]

    /// Whether a trackpad swipe can move to the previous or next image (false for images in the compare view)
    var allowsSwipe = true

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
    private func handleSwipe(_ event: NSEvent) -> Bool {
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
    /// The time of the previous frame of the swipe return animation
    private var swipeSettleLastTime: TimeInterval = 0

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
    private func resetSwipe() {
        swipeSettleTimer?.invalidate()
        swipeSettleTimer = nil
        guard swipeOffset != 0 else { return }
        swipeOffset = 0
        needsDisplay = true
    }

    /// Places the layer of the previous or next image shown alongside during a swipe (fitted to the window like the current image)
    private func placeNeighborLayer() {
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

    // MARK: - Compare view (linked zoom)

    /// Called when the zoom factor or position changes (so the other images in the compare view move the same way).
    /// The position is how far the image's center is offset, relative to the displayed image's size
    /// (so images of different sizes can show the same area)
    var onViewChange: ((_ zoomFactor: CGFloat, _ relativeOffset: CGPoint) -> Void)?
    /// The zoom factor and position of the other images to match when the image loads (for the compare view)
    var syncedViewState: (() -> (zoomFactor: CGFloat, relativeOffset: CGPoint)?)?
    /// The last reported (or matched) zoom factor and position, so the same values aren't reported again and again
    private var lastReportedView: (zoomFactor: CGFloat, relativeOffset: CGPoint)?
    /// The other images' zoom factor and position last matched, and what this image could show of them (within its limits).
    /// While this image stays at the limited values, the other images' values are reported instead,
    /// so panning this image doesn't pull the others back to its limits
    private var syncedRequest: (requested: (zoomFactor: CGFloat, relativeOffset: CGPoint),
                                applied: (zoomFactor: CGFloat, relativeOffset: CGPoint))?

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
                                     imageSize: pointSize, area: imageArea.size, maxScale: maxScale)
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

    // MARK: - Prefetching neighboring images

    /// The neighboring images to prefetch (next and previous, plus the next image to show during a slideshow). The model answers
    var prefetchCandidates: (() -> [(url: URL, modified: Date?, identity: UInt64?)])?

    /// Identifies a loaded image (the image, its modification date, its file identifier and the size limit it was loaded with).
    /// The file identifier tells apart two files whose names were swapped while having the same modification date
    private struct DecodedKey: Hashable {
        let url: URL
        let modified: Date?
        let identity: UInt64?
        let limit: Int
    }
    /// The key of the shown image
    private func currentKey(limit: Int) -> DecodedKey? {
        url.map { DecodedKey(url: $0, modified: source.modified, identity: source.identity, limit: limit) }
    }
    private func candidateKeys(limit: Int) -> [DecodedKey] {
        (prefetchCandidates?() ?? []).map { DecodedKey(url: $0.url, modified: $0.modified, identity: $0.identity, limit: limit) }
    }
    /// Loaded images (the current image and its neighbors), shown without waiting when moving to them
    private var decodedCache: [DecodedKey: DecodedImage] = [:]
    /// Images being prefetched (moving to one of them waits for it instead of loading it again)
    private var prefetching: [DecodedKey: Task<DecodedImage?, Never>] = [:]

    /// Loads the current image's neighbors in the background. Releases images other than the current one and its neighbors (to save memory)
    /// Cancels prefetching images that are no longer the shown image or its neighbors
    /// (when moving on quickly, so images passed aren't decoded)
    private func cancelUnwantedPrefetches() {
        guard !prefetching.isEmpty else { return }
        let limit = displayPixelLimit
        var wanted = Set(candidateKeys(limit: limit))
        if let current = currentKey(limit: limit) { wanted.insert(current) }
        for (key, task) in prefetching where !wanted.contains(key) {
            task.cancel()
            prefetching[key] = nil
        }
    }

    private func prefetchNeighbors() {
        let limit = displayPixelLimit
        var wanted: Set<DecodedKey> = []
        if let current = currentKey(limit: limit) { wanted.insert(current) }
        let neighbors = candidateKeys(limit: limit)
        wanted.formUnion(neighbors)
        decodedCache = decodedCache.filter { wanted.contains($0.key) }
        cancelUnwantedPrefetches()
        for key in neighbors where decodedCache[key] == nil && prefetching[key] == nil {
            // After the current image's loading (lower priority; no inversion even when waiting on ImageIO's internal work).
            // If it's cancelled (no longer a neighbor) before its turn comes, it isn't decoded
            let task = Task.detached(priority: .utility) { () -> DecodedImage? in
                Task.isCancelled ? nil : CanvasView.decodeImage(at: key.url, maxPixel: key.limit)
            }
            prefetching[key] = task
            Task { [weak self] in
                let decoded = await task.value
                guard let self else { return }
                if self.prefetching[key] == task { self.prefetching[key] = nil }
                // If it moved to another image before loading finished and this is no longer a neighbor (or the shown image), release it
                let isShown = self.currentKey(limit: key.limit) == key
                let stillWanted = isShown || self.candidateKeys(limit: key.limit).contains(key)
                if stillWanted, let decoded { self.decodedCache[key] = decoded }
            }
        }
    }

    // MARK: - Sliding to the previous or next image

    /// The slide's duration (seconds)
    nonisolated fileprivate static let slideDuration: TimeInterval = 0.25
    /// The duration of the current transition (seconds). Longer in a slideshow
    private var currentSlideDuration: TimeInterval = CanvasView.slideDuration
    /// If the next image takes longer than this to load, switch without sliding (seconds),
    /// to avoid a late slide after waiting for a large image
    private static let slideMaxWait: TimeInterval = 0.5

    /// The slide to start when the next image loads
    private struct PendingSlide {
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
    private var pendingSlide: PendingSlide?
    /// A copy of the previous image during a slide (nil when not sliding)
    private var slideSnapshot: LayerSnapshot?
    /// 1 = next (push out to the left), -1 = previous (push out to the right)
    private var slideDirection: CGFloat = 1
    /// The current transition animation (slide or crossfade)
    private var slideStyle: TransitionStyle = .slide
    private var slideStartedAt: TimeInterval = 0
    private var slideStartProgress: CGFloat = 0
    private var slideTimer: Timer?

    /// The slide's progress (0 to 1), slowing toward the end
    private var slideEasedProgress: CGFloat {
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
    private func startPendingSlide() {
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
    private func finishSlide() {
        slideTimer?.invalidate()
        slideTimer = nil
        guard slideSnapshot != nil else { return }
        slideSnapshot = nil
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        clampZoomToMaximum()
        clampOffset()
        needsDisplay = true
        // Report the scale on window resize (and the report deferred until layout)
        if image != nil, newSize.width > 0, newSize.height > 0,
           newSize != oldSize || notifyOnNextLayout {
            notifyOnNextLayout = false
            notifyScale()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true   // Repaint the background color (dark or light)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        clampOffset()
        vectorContents = nil  // When the screen resolution changes, redraw SVGs and the like
        needsDisplay = true
        // Moved to a sharper screen (e.g. from an external display to a Retina one): the image loaded to fit the
        // other screen may now lack detail at the same size on screen, so reload it at the original size if so
        loadFullResolutionIfNeeded()
        // Moved to a screen with other colors: decode the frames still to come in its color space
        // (playing continues from the frame it's on)
        if isFrameAnimationRunning, window?.colorSpace?.cgColorSpace != frameColorSpace {
            startAnimationIfNeeded()
        }
    }

    /// Screen pixels per point. Tests set backingScaleOverride, as a view outside a window has no screen
    private var backingScale: CGFloat { backingScaleOverride ?? window?.backingScaleFactor ?? 2 }
    /// Replaces the screen's scale (for tests)
    var backingScaleOverride: CGFloat?

    /// Whether entering or leaving full screen is in progress
    private var isChangingFullScreen = false
    nonisolated(unsafe) private var fullScreenObservers: [any NSObjectProtocol] = []

    /// Gets notified when entering or leaving full screen starts and finishes, and when the window is hidden or shown
    private func observeFullScreenChanges() {
        fullScreenObservers.forEach(NotificationCenter.default.removeObserver)
        fullScreenObservers = []
        guard let window else { return }
        let center = NotificationCenter.default
        let changes: [(Notification.Name, Bool)] = [
            (NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, true),
            (NSWindow.didEnterFullScreenNotification, false), (NSWindow.didExitFullScreenNotification, false),
        ]
        for (name, changing) in changes {
            fullScreenObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isChangingFullScreen = changing }
            })
        }
        // Pause animated images while the window can't be seen
        fullScreenObservers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                      object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let window else { return }
                self?.windowVisibilityChanged(isVisible: window.occlusionState.contains(.visible))
            }
        })
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeFullScreenChanges()
        if window == nil {
            isWindowHidden = false   // Decided again by the next window's notifications
            stopAnimation()
            cancelResetAnimation()
            cancelZoomAnimation()
            endPanning()
        } else {
            startAnimationIfNeeded()
        }
    }

    // MARK: - Input

    override func scrollWheel(with event: NSEvent) {
        if handleSwipe(event) { return }
        zoomByScroll(event)
    }

    /// Zooms with vertical wheel or trackpad movement
    private func zoomByScroll(_ event: NSEvent) {
        let delta: CGFloat
        let k: CGFloat
        if event.hasPreciseScrollingDeltas {
            delta = event.scrollingDeltaY
            k = 0.01
        } else {
            delta = event.deltaY
            k = 0.1
        }
        guard delta != 0 else { return }
        // Apply continuous trackpad scrolling immediately, and animate notched wheels smoothly
        zoom(by: exp(delta * k), anchor: convert(event.locationInWindow, from: nil),
             animated: !event.hasPreciseScrollingDeltas)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, anchor: convert(event.locationInWindow, from: nil), animated: false)
    }

    override func mouseDown(with event: NSEvent) {
        guard !zoomLocked else { return }
        finishSlide()
        if event.clickCount == 2 {
            resetZoom()
            return
        }
        cancelResetAnimation()
        cancelZoomAnimation()
        lastDragPoint = convert(event.locationInWindow, from: nil)
        // The closed hand cursor while panning
        if image != nil, !isPanning {
            NSCursor.closedHand.set()
            isPanning = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        endPanning()
    }

    private func endPanning() {
        guard isPanning else { return }
        isPanning = false
        refreshCursor()   // Back to the open hand (if the pointer moved over a button or the like, leave it)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        offset.x += p.x - lastDragPoint.x
        offset.y += p.y - lastDragPoint.y
        lastDragPoint = p
        clampOffset()
        needsDisplay = true
    }
}
