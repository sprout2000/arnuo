import AppKit

/// The image view that handles zooming, panning and resetting with a double-click.
/// The stored state is here; decoding, animated images, swipes, the compare view's linked zoom and the slide
/// between images are in the CanvasView+ files (extensions can't hold stored properties)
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
        /// - Parameter listedIdentity: The file identifier the folder listing recorded for a URL (nil when it isn't listed).
        ///   Whether the other name still holds the file is decided from the listing rather than by reading the file:
        ///   this runs on the main actor, where a read on a stalled file server would hang the window
        func isSameImage(as other: Source, listedIdentity: (URL) -> UInt64?) -> Bool {
            if self == other { return true }
            guard let url, let otherURL = other.url, modified == other.modified else { return false }
            if let identity, let otherIdentity = other.identity, identity != otherIdentity { return false }
            if url == otherURL { return true }
            guard let identity, identity == other.identity else { return false }
            if url.path.compare(otherURL.path, options: .caseInsensitive) == .orderedSame { return true }
            return listedIdentity(otherURL) != identity
        }
    }

    var source = Source() {
        didSet {
            guard source != oldValue else { return }
            if source.url != oldValue.url { accessibilityNameDidChange(hadImage: oldValue.url != nil) }
            // When it was only renamed, keep showing it as it is (without reloading or resetting the zoom)
            if source.isSameImage(as: oldValue, listedIdentity: listedIdentity), let old = oldValue.url, let new = source.url {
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

    /// The file identifier the folder listing recorded for a URL (ViewerModel.fileIdentifiers), set by the view
    /// hosting the canvas. Tells a rename (the old name no longer holds the file) from a hard link without reading
    /// the file on the main actor. Unknown (nil) counts as no longer holding it, so the image is kept as it is
    var listedIdentity: (URL) -> UInt64? = { _ in nil }

    /// Shows an image with its rotation. A newly loaded image takes its rotation when it appears
    /// (the image still shown while it loads keeps its own); for the same image, the rotation applies right away
    func show(_ newSource: Source, quarterTurns turns: Int) {
        if newSource.isSameImage(as: source, listedIdentity: listedIdentity) {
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
    var url: URL? { source.url }

    var image: NSImage? {
        didSet {
            if image !== oldValue {
                bitmapContents = nil
                vectorContents = nil
            }
        }
    }
    var baseSize: CGSize = .zero

    /// The factor relative to the fit scale (1 = fit / minimum)
    var zoomFactor: CGFloat = 1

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
    /// Whether fitted to the window or on the way back to it (Fit to Window's animation, or a zoom out that ends there).
    /// ← and → go by this: pressed right after Fit to Window, they move to the previous or next image instead of panning,
    /// which would stop the animation halfway
    var isFittedOrReturningToFit: Bool {
        if resetTimer != nil { return true }
        if zoomTimer != nil { return abs(targetZoom - 1) < 1e-6 }
        return abs(zoomFactor - 1) < 1e-6
    }
    /// Whether the image moved to is still loading (the one shown is an earlier image)
    var isLoadingImage: Bool { displayedGeneration != loadGeneration }
    /// Called when a newly loaded image appears, or turns out to be unreadable (the slideshow waits for this)
    var onImageShown: (() -> Void)?
    /// Whether a zoom animation is running
    var isZoomAnimating: Bool { zoomTimer != nil }
    var offset: CGPoint = .zero
    private var lastDragPoint: CGPoint = .zero

    // MARK: - Animated images (the state; the playback is in CanvasView+Animation.swift)

    /// The frame currently shown for an animated image (nil if not animating frames)
    var animatedFrame: CGImage?
    /// Whether the current image is an animated image whose frames are played (GIF, APNG, animated WebP)
    var isFrameAnimated = false
    /// The EXIF orientation applied to each animation frame
    var frameOrientation = 1
    /// The frame animation number. Stopping or switching images ignores frames still arriving from the previous one
    var frameAnimationGeneration = 0
    /// Whether animation frames are being stepped through
    var isFrameAnimationRunning = false
    /// The current image's number of frames, how many times it plays (nil to repeat forever)
    /// and how long each frame is shown (seconds)
    var frameAnimationInfo: (count: Int, loops: Int?, durations: [Double]) = (0, nil, [])
    /// Decodes the playing animation's frames in the background. nonisolated(unsafe) so deinit can cancel it
    nonisolated(unsafe) var frameDecoder: AnimationFrameDecoder?
    /// The shown animation's file read into memory (on a disk that can be ejected), so playing it again after a
    /// pause doesn't read it again. Let go of when another image is shown, and with the view
    var keptFrameRead: AnimationFrameDecoder.KeptRead?
    /// Shows the next frame when the current one's duration is up. nil while waiting for the next frame to be decoded
    nonisolated(unsafe) var frameTimer: Timer?
    /// Frames decoded and waiting for their turn, in order
    var pendingFrames: [AnimationFrameDecoder.Frame] = []
    /// How long the frame on screen still had to stay when the animation stopped (e.g. paused under the editor).
    /// Playing again keeps it that long before the next frame, so a pause doesn't cut a frame short. nil if none
    var heldFrameTimeLeft: TimeInterval?
    /// The color space the playing animation's frames are decoded into (the window's when it started)
    var frameColorSpace: CGColorSpace?
    /// How far the animated image has played, so it continues from there after a pause
    /// (rather than starting over with its full loop count). nil until it starts playing
    var frameProgress: FrameProgress?

    /// Whether an animated image (GIF, APNG, WebP) is playing
    var isAnimating: Bool { isFrameAnimationRunning }
    /// How many animation frames have been shown since the current image was set.
    /// Lets tests check that frames keep arriving, which isAnimating alone can't show.
    /// Only CanvasView+Animation (on showing a frame) and apply (on a new image) write it; others only read it.
    /// It can't be private(set), as the writer is in another file
    var shownFrameCount = 0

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

    // MARK: - Zoom, loading and rotation state

    nonisolated(unsafe) private var resetTimer: Timer?
    nonisolated(unsafe) private var zoomTimer: Timer?
    var targetZoom: CGFloat = 1
    var targetOffset: CGPoint = .zero
    private var isPanning = false
    private var notifyOnNextLayout = false
    /// The load number. If the image switches while loading in the background, the stale result is discarded
    var loadGeneration = 0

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
    let maxScale: CGFloat = 4
    /// In the compare view, the zoom factor every compared image can reach, so they always show the same zoom
    /// (nil: only this image's own limit). Lowering it brings a zoom beyond it back within
    var sharedZoomLimit: CGFloat? {
        didSet {
            guard sharedZoomLimit != oldValue, image != nil else { return }
            if zoomFactor > zoomLimit || targetZoom > zoomLimit {
                clampZoomToMaximum()
                clampOffset()
                needsDisplay = true
            }
            notifyScale()   // The toolbar's maximum changes
        }
    }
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
    let neighborLayer = CALayer()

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
    var pointSize: CGSize {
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
    var imageArea: CGRect {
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
    var fitScale: CGFloat {
        Self.fitScale(imageSize: pointSize, area: imageArea.size)
    }

    /// The scale when fitted to the window (no larger than actual size)
    nonisolated static func fitScale(imageSize size: CGSize, area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return 1 }
        return min(1, min(area.width / size.width, area.height / size.height))
    }

    var currentScale: CGFloat { fitScale * zoomFactor }

    /// The largest zoom factor this image can reach by itself: 400% of its actual size (at least fitted to the window)
    var ownZoomLimit: CGFloat { max(1, maxScale / fitScale) }

    /// The largest zoom factor allowed: its own, or in the compare view the one all the images can reach, if lower
    var zoomLimit: CGFloat { min(ownZoomLimit, max(1, sharedZoomLimit ?? .infinity)) }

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
    var displayedGeneration = 0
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
            // Not stopped, and still for the name it was read from: a RAW file renamed while its preview is shown
            // keeps the generation, and a development that had already started finishes even when cancelled, so after
            // two names were swapped it may hold the other image (renameLoaded develops it again from the new name).
            // Stopped counts too, as the name alone can't tell: swapped and swapped back, the name is current again.
            // Only loadImage and renameLoaded stop these tasks, and only when their result is no longer wanted
            guard !Task.isCancelled, let self, generation == self.loadGeneration, self.url == url else { return }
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
                // Stopped by another rename, or renamed again meanwhile: it may hold the other image
                guard !Task.isCancelled, let self, generation == self.loadGeneration, self.url == new,
                      let decoded else { return }
                self.decodedCache[key] = decoded
                if self.showingRawPreview { self.replaceRawPreview(with: decoded) }
            })
            return
        }
        // The original size being loaded for zooming in is read from the old name too (and wouldn't be requested again
        // if that fails), so request it again from the new name
        if fullResolutionRequested, isReducedImage {
            fullResolutionRequested = false
            // Stop the one reading the old name even if it isn't requested again here (zoomed back out meanwhile):
            // after names were swapped, the old name holds another image
            fullResolutionTask?.cancel()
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
        // The previous animation's contents read into memory aren't needed any more (a new image starts afresh)
        keptFrameRead = nil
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
        onImageShown?()
    }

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
            // Still for the name it was read from: a rename keeps the generation, and a decode that had already
            // started finishes even when cancelled, so after two names were swapped it may hold the other image.
            // A stopped one is never used (swapped and swapped back, the name alone would match again)
            guard !Task.isCancelled, let self, generation == self.loadGeneration, self.url == url,
                  let decoded else { return }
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

    /// Reports the current scale and its minimum and maximum (for the zoom level field and the slider)
    func notifyScale() {
        guard image != nil, bounds.width > 0, bounds.height > 0 else {
            notifyOnNextLayout = true   // If not laid out yet, report once the size is set
            return
        }
        let fit = fitScale
        onZoomStateChange?(currentScale, fit, fit * zoomLimit)
        loadFullResolutionIfNeeded()
    }

    // MARK: - Zoom and pan

    /// Zooms. With animated true, moves smoothly toward the target
    /// (repeated calls accumulate the target and follow from the current display)
    func zoom(by factor: CGFloat, anchor: CGPoint? = nil, animated: Bool = true) {
        guard !zoomLocked, image != nil, pointSize.width > 0 else { return }
        onUserZoom?()   // Show the zoom level even when it can't zoom further
        finishSlide()   // If in the middle of a slide, finish it before zooming
        abandonSwipe()  // And return an image moved aside by a swipe (magnify doesn't zoom during a swipe)
        cancelResetAnimation()
        let area = imageArea
        let anchor = anchor ?? CGPoint(x: area.midX, y: area.midY)
        let fit = fitScale
        let animating = zoomTimer != nil
        let baseZoom = animating ? targetZoom : zoomFactor
        let baseOffset = animating ? targetOffset : offset

        // Lower limit = fit (window or actual size), upper limit = the absolute scale maxScale
        let newZoom = min(max(baseZoom * factor, 1), zoomLimit)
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
    func cancelZoomAnimation() {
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

    /// Sets the scale directly, keeping the center
    /// - Parameter animated: Whether to move there smoothly, as zooming with keys does (the zoom menu). The slider
    ///   passes false, so the image follows the knob as it's dragged
    func setScale(_ scale: CGFloat, animated: Bool = false) {
        guard image != nil else { return }
        let base = fitScale * (zoomTimer != nil ? targetZoom : zoomFactor)
        guard base > 0, scale > 0 else { return }
        zoom(by: scale / base, animated: animated)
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

    func cancelResetAnimation() {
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
        guard fitScale > 0 else { return }
        let limit = zoomLimit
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

    /// The image to put on the layer (matching the displayed pixelSize; bitmaps are the same at any size).
    /// (internal so tests can use it)
    func layerContents(pixelSize: CGSize) -> CGImage? {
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
            // Drawn at exactly these pixels (size already has the screen's scale; cgImage(forProposedRect:) would
            // apply it again, drawing four times the pixels on Retina and past the texture limit)
            guard let rendered = image.drawnBitmap(width: Int(size.width), height: Int(size.height)) else { return nil }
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
    func place(_ target: CALayer, contents: CGImage?, in rect: CGRect, quarterTurns turns: Int) {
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
        if let snapshot = slide.snapshot {
            snapshotLayer.contents = snapshot.contents
            snapshotLayer.bounds = snapshot.bounds
            snapshotLayer.position = snapshot.position
            snapshotLayer.setAffineTransform(snapshot.transform)
            snapshotLayer.magnificationFilter = snapshot.magnification
            snapshotLayer.isHidden = snapshot.contents == nil
            let progress = slideEasedProgress
            if slide.style == .crossfade {
                // During a crossfade: fade the previous image out in place while fading the new one in
                snapshotLayer.opacity = Float(1 - progress)
                imageLayer.opacity = Float(progress)
            } else {
                // During a slide: push the previous image out while bringing the new one in from the other side
                let moved = width * progress * slide.direction
                // Convert the horizontal shift to layer coordinates (the x axis points the same way as the view's)
                snapshotLayer.position.x -= moved
                imageShift = width * slide.direction - moved
            }
        } else if !snapshotLayer.isHidden {
            snapshotLayer.isHidden = true
            snapshotLayer.contents = nil
        }

        // During a swipe: move the current image with the fingers, and show the previous or next image in the space left
        if slide.snapshot == nil, swipe.offset != 0 {
            imageShift = swipe.offset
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
        // Smooth when enlarged (the zoom stops at maxScale, so there's no zoom large enough for sharp pixel edges)
        imageLayer.magnificationFilter = .linear
        place(imageLayer, contents: contents, in: rect, quarterTurns: quarterTurns)
    }

    /// The current image layer's appearance (used as the previous image pushed out by a slide), shifted sideways by shift
    func imageLayerSnapshot() -> LayerSnapshot? {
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
    struct LayerSnapshot {
        let contents: Any?
        let bounds: CGRect
        let position: CGPoint
        let transform: CGAffineTransform
        let magnification: CALayerContentsFilter
    }

    // MARK: - Trackpad swipes to the previous or next image (the state; the handling is in CanvasView+Swipe.swift)

    /// The image a swipe can move to (1 = next, -1 = previous). nil if there's none or it can't move (during a slideshow)
    var swipeNeighbor: ((Int) -> (url: URL, modified: Date?, identity: UInt64?, quarterTurns: Int)?)?
    /// Called when a swipe decides to move to the previous or next image (1 = next, -1 = previous). true if it moved
    var onSwipeCommit: ((Int) -> Bool)?

    /// Where the current swipe is and how it moves (see SwipeState)
    var swipe = SwipeState()

    /// Whether a trackpad swipe can move to the previous or next image (false for images in the compare view)
    var allowsSwipe = true

    // MARK: - Compare view (linked zoom: the state; the matching is in CanvasView+Compare.swift)

    /// Called when the zoom factor or position changes (so the other images in the compare view move the same way).
    /// The position is how far the image's center is offset, relative to the displayed image's size
    /// (so images of different sizes can show the same area)
    var onViewChange: ((_ zoomFactor: CGFloat, _ relativeOffset: CGPoint) -> Void)?
    /// The zoom factor and position of the other images to match when the image loads (for the compare view)
    var syncedViewState: (() -> (zoomFactor: CGFloat, relativeOffset: CGPoint)?)?
    /// The last reported (or matched) zoom factor and position, so the same values aren't reported again and again
    var lastReportedView: (zoomFactor: CGFloat, relativeOffset: CGPoint)?
    /// The other images' zoom factor and position last matched, and what this image could show of them (within its limits).
    /// While this image stays at the limited values, the other images' values are reported instead,
    /// so panning this image doesn't pull the others back to its limits
    var syncedRequest: (requested: (zoomFactor: CGFloat, relativeOffset: CGPoint),
                        applied: (zoomFactor: CGFloat, relativeOffset: CGPoint))?

    // MARK: - Prefetching neighboring images

    /// The neighboring images to prefetch (next and previous, plus the next image to show during a slideshow). The model answers
    var prefetchCandidates: (() -> [(url: URL, modified: Date?, identity: UInt64?)])?

    /// Identifies a loaded image (the image, its modification date, its file identifier and the size limit it was loaded with).
    /// The file identifier tells apart two files whose names were swapped while having the same modification date
    struct DecodedKey: Hashable {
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
    var decodedCache: [DecodedKey: DecodedImage] = [:]
    /// Images being prefetched (moving to one of them waits for it instead of loading it again)
    private var prefetching: [DecodedKey: Task<DecodedImage?, Never>] = [:]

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

    /// Loads the current image's neighbors in the background. Releases images other than the current one and its neighbors (to save memory)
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

    // MARK: - Sliding to the previous or next image (the state; the transition is in CanvasView+Transition.swift)

    /// The slide to start when the next image loads (a swipe prepares one too)
    var pendingSlide: PendingSlide?
    /// The transition running now (see SlideState)
    var slide = SlideState()

    // MARK: - View, window and screen changes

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
        // Not during a swipe, nor the rest of one called off before the fingers lifted: a slight pinch while swiping
        // would cancel it, and zoom an image that is moved aside or just appeared
        guard !swallowsPinch(event) else { return }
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
