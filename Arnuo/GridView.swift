import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The thumbnail strip shown in a row at the bottom of the window
struct ThumbnailStrip: View {
    @ObservedObject var model: ViewerModel

    /// The height of the thumbnail strip (84 for the thumbnail + 16 of margins + the scroll bar)
    static let height: CGFloat = 100 + ThinScroller.thickness

    /// How many times centering was requested. A new request cancels the finishing step of the previous one
    @State private var scrollGeneration = 0
    /// The image of the thumbnail in the middle of the strip (the ScrollView's scroll position).
    /// Setting it to the current image before the strip appears shows it centered from the start
    @State private var centeredURL: URL?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    let checked = Set(model.compareSelection)
                    let selectionFull = model.isCompareSelectionFull
                    let current = model.currentURL
                    // (The list itself, not a copy numbered by enumerated(): it's drawn again on every model change.
                    // A thumbnail's position is looked up only when it's clicked)
                    ForEach(model.files, id: \.self) { url in
                        let isChecked = checked.contains(url)
                        ThumbnailCell(url: url, modified: model.modificationDates[url],
                                      identity: model.fileIdentifiers[url],
                                      // While comparing, don't mark the current image (orange border)
                                      isSelected: !model.isComparing && url == current,
                                      isChecked: isChecked,
                                      // Once images are being checked for comparison, show checkboxes on all thumbnails
                                      showsCheckbox: !checked.isEmpty,
                                      // When showing a single image, the current image's thumbnail has no checkbox
                                      // (checking another image checks the current image automatically)
                                      hidesCheckbox: checked.isEmpty && url == current,
                                      checkboxDisabled: !isChecked && selectionFull,
                                      onToggleCheck: { model.toggleCompare(url) }) {
                            guard let i = model.files.firstIndex(of: url) else { return }
                            let selectsImage = model.compareSelection.isEmpty
                            model.thumbnailTapped(i)
                            // Also center when the current image's thumbnail is clicked (the shown image doesn't change)
                            if selectsImage { scrollToSelection(proxy, animated: true) }
                        }
                    }
                }
                .scrollTargetLayout()   // Each thumbnail is a marker for the scroll position (centeredURL)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
                // Turn vertical mouse wheel scrolling into horizontal scrolling, and use a thin, always-visible scroll bar
                .background(HorizontalWheelScroller())
            }
            .scrollPosition(id: $centeredURL, anchor: .center)
            // Thumbnail (84) + margins (16) + scroll bar (ThinScroller.thickness)
            .frame(height: Self.height)
            // Also center the current image again when the strip's width is set (right after the window opens) or changes.
            // Right after opening, a scroll requested while the width is still 0 doesn't land in the right place
            .background(GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size.width) { scrollToSelection(proxy, animated: false) }
            })
            .onAppear {
                // Set the scroll position before the strip appears, so it doesn't jump from the left end to the center
                centeredURL = model.currentURL
                scrollToSelection(proxy, animated: false)
            }
            // Watch the image, not the index (so it also moves when an image from another folder happens to have the same index)
            .onChange(of: model.currentURL) {
                scrollToSelection(proxy, animated: true)
            }
        }
    }

    /// What a thumbnail drag carries: the image file's URL, so Finder copies the file under its own name
    /// (handing over its contents instead would have Finder add the type's extension: "a.jpg.jpeg")
    /// (internal so tests can read it)
    /// An image listed through a symbolic link hands over the file it points to: Finder would copy the link itself,
    /// and a relative one points nowhere from its new place
    static func dragItem(for url: URL) -> NSItemProvider {
        let file = ViewerModel.isSymbolicLink(url) ? url.resolvingSymlinksInPath() : url
        return NSItemProvider(object: file as NSURL)
    }

    /// Whether a drop on the window ends a drag that started in Arnuo (a thumbnail from the strip, the only thing
    /// dragged from it), so it isn't opened as a file from Finder would be (ending a comparison or a slideshow).
    /// Arnuo runs that drag itself: the drop comes with the mouse button's release in one of its windows. A drag from
    /// another app doesn't (its events go to that app). Neither a type of Arnuo's own (SwiftUI puts only the file URL
    /// on the drag pasteboard) nor the start of the drag (SwiftUI doesn't always ask for the item again) can tell
    /// - Parameter event: The event being handled when the drop arrives (`NSApp.currentEvent`)
    static func isOwnDrag(dropEvent event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseUp, event.windowNumber > 0 else { return false }
        // Right away: the drop comes a few milliseconds after the release. A click in the window just before a file
        // is dragged from a background Finder window (without bringing Finder forward) is older than that
        return ProcessInfo.processInfo.systemUptime - event.timestamp < 0.25
    }

    /// Shows the selected image as close to the center as possible
    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        scrollGeneration += 1
        let generation = scrollGeneration
        // Also align the ScrollView's scroll position value with the current image
        if centeredURL != model.currentURL {
            if animated {
                withAnimation(.easeInOut(duration: 0.25)) { centeredURL = model.currentURL }
            } else {
                centeredURL = model.currentURL
            }
        }
        Task { @MainActor in
            // SwiftUI may ignore a request made in the same update in which the current image changed,
            // so request it after the update
            await Task.yield()
            guard generation == scrollGeneration, let url = model.currentURL else { return }
            if animated {
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(url, anchor: .center) }
            } else {
                proxy.scrollTo(url, anchor: .center)
            }
            // In case the animation lost to trackpad momentum scrolling, or the thumbnails weren't laid out yet right after
            // opening, wait a little and center again (nothing moves if it's already centered)
            try? await Task.sleep(for: .milliseconds(350))
            guard generation == scrollGeneration, let url = model.currentURL else { return }
            proxy.scrollTo(url, anchor: .center)
        }
    }
}

private struct ThumbnailCell: View {
    let url: URL
    /// The file's modification date. When it changes (overwritten), the thumbnail is made again
    let modified: Date?
    /// The file's identifier. When it changes (replaced by another file with the same date), the thumbnail is made again
    let identity: UInt64?
    let isSelected: Bool
    /// Whether the image is checked for comparison (checkbox)
    let isChecked: Bool
    /// Whether to show the checkbox even without the pointer over it (while images are checked for comparison)
    let showsCheckbox: Bool
    /// Whether to hide the checkbox (the current image while showing a single image)
    let hidesCheckbox: Bool
    /// Whether the checkbox is disabled (the limit is reached and this image isn't checked)
    let checkboxDisabled: Bool
    let onToggleCheck: () -> Void
    let action: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovering = false

    private var borderColor: Color {
        if isChecked { return .accentColor }            // Checked for comparison
        if isSelected { return .orange }                // A different color when selected
        if isHovering { return .accentColor }           // Changes color on hover
        return Color.secondary.opacity(0.35)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Color.clear
            .frame(width: 84, height: 84)
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .padding(5)
                }
            }
            // For VoiceOver and Voice Control: a button named after the file that shows the image
            // (the checkbox below stays a separate element)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: url.lastPathComponent))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
            .background(Color.secondary.opacity(0.08))
            .clipShape(shape)
            // Selected and hovered thumbnails have the same width (3pt). Others have a thin border (2pt)
            .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected || isChecked || isHovering ? 3 : 2))
            // The checkbox at the top right (to check the image for comparison). Shown on hover and while checked
            .overlay(alignment: .topTrailing) {
                if !hidesCheckbox, isHovering || isChecked || showsCheckbox {
                    CompareCheckbox(name: url.lastPathComponent, isChecked: isChecked, disabled: checkboxDisabled,
                                    action: onToggleCheck)
                        .padding(5)
                }
            }
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: action)
            // Dragging a thumbnail hands its image file to other apps, such as Finder, Mail or Messages.
            // The image on the canvas can't be dragged out: a drag there pans
            .onDrag { ThumbnailStrip.dragItem(for: url) }
            .help(url.lastPathComponent)
            .task(id: ThumbnailKey(url: url, modified: modified, identity: identity)) {
                let image = await Thumbnailer.thumbnail(for: url, modified: modified, identity: identity)
                // Don't write if cancelled (scrolled out of view, or overwritten and being made again),
                // so a late nil from the cancelled side doesn't clear the new thumbnail
                guard !Task.isCancelled else { return }
                thumbnail = image
            }
    }
}

/// The checkbox at the top right of a thumbnail, to check the image for comparison
private struct CompareCheckbox: View {
    /// The image's file name (read by VoiceOver, so the checkboxes can be told apart)
    let name: String
    let isChecked: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(isChecked ? Color.accentColor : Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.white.opacity(isChecked ? 0 : 0.85), lineWidth: 1.5)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .help("Select to Compare (up to 4 images, Esc to clear)")
        .accessibilityLabel("Select to Compare (up to 4 images, Esc to clear)")
        .accessibilityValue(Text(verbatim: name))
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
}

/// Scrolls sideways with vertical mouse wheel movement while the pointer is over the thumbnail strip.
///
/// SwiftUI's horizontal ScrollView doesn't react to the vertical wheel, so this view placed inside it
/// finds the enclosing NSScrollView and scrolls it directly
private struct HorizontalWheelScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WheelView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WheelView: NSView {
        // nonisolated(unsafe) so it can be removed in deinit (outside the main actor)
        nonisolated(unsafe) private var monitor: Any?
        nonisolated(unsafe) private var styleObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // Let clicks through to the thumbnails

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                removeMonitor()
            } else if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.handle(event) ?? event
                }
            }
            if window != nil {
                // Set it up once the enclosing NSScrollView exists
                DispatchQueue.main.async { [weak self] in self?.configureScroller() }
                if styleObserver == nil {
                    // Changing Show scroll bars in System Settings resets it, so apply it again
                    styleObserver = NotificationCenter.default.addObserver(
                        forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                        object: nil, queue: .main) { [weak self] _ in
                            // Notifications arrive on the main queue
                            MainActor.assumeIsolated { self?.configureScroller() }
                        }
                }
            }
        }

        override func layout() {
            super.layout()
            configureScroller()
        }

        /// Makes the scroll bar a thin bar as wide as an overlay scroll bar on hover.
        /// Shown only when the thumbnails overflow, and then always, even when not scrolling
        private func configureScroller() {
            guard let scrollView = enclosingScrollView else { return }
            if !(scrollView.horizontalScroller is ThinScroller) {
                scrollView.horizontalScroller = ThinScroller()
            }
            // Don't use the overlay style (it only appears while scrolling)
            if scrollView.scrollerStyle != .legacy { scrollView.scrollerStyle = .legacy }
            if !scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = true }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }   // Hide it when nothing overflows
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
            styleObserver = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window,
                  let scrollView = enclosingScrollView,
                  let documentView = scrollView.documentView else { return event }
            let point = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(point) else { return event }
            // The editor is overlaid on the strip; leave its scrolling (such as the side panel) to it
            guard !ViewerModel.shared.isEditing else { return event }
            // Leave horizontal input, such as trackpad swipes and Shift+wheel, as it is
            guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }

            // A regular mouse wheel moves little per notch, so amplify it
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 20
            let clip = scrollView.contentView
            let maxX = max(0, documentView.frame.width - clip.bounds.width)
            var origin = clip.bounds.origin
            origin.x = min(max(origin.x - delta, 0), maxX)   // Scrolling down moves to the right
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            return nil
        }
    }
}

/// The key for loading and caching thumbnails (the file, its modification date and its file identifier).
/// The identifier tells apart a file that replaced another under the same name with the same date (e.g. a copy that kept its date)
struct ThumbnailKey: Hashable {
    let url: URL
    let modified: Date?
    var identity: UInt64? = nil

    var cacheKey: NSString {
        "\(url.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(identity.map(String.init) ?? "-")" as NSString
    }
}

/// A thin scroll bar for the thumbnail strip.
///
/// About as wide as macOS's overlay scroll bar on hover, and always visible.
/// The track is very faint, and the knob is drawn as a rounded bar
final class ThinScroller: NSScroller {
    /// The width of the whole scroll bar
    static let thickness: CGFloat = 11
    /// The inset of the knob and the track from the scroll bar's edges
    private static let inset: CGFloat = 2

    // Don't use the overlay style (so it's always visible)
    override class var isCompatibleWithOverlayScrollers: Bool { false }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        thickness
    }

    /// Redraws the knob and the track when switching between dark and light mode
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Don't draw the standard background or border
        drawKnobSlot(in: bounds, highlight: false)
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        let rect = slotRect.insetBy(dx: Self.inset, dy: Self.inset)
        let radius = min(rect.width, rect.height) / 2
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    override func drawKnob() {
        let rect = self.rect(for: .knob).insetBy(dx: Self.inset, dy: Self.inset)
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = min(rect.width, rect.height) / 2
        NSColor.labelColor.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }
}

enum Thumbnailer {
    /// ICO and ICNS files contain images of several sizes, and the first may be a small one.
    /// Returns the index of the largest image (for other formats, the primary image: a HEIF file may store it
    /// after other images, and ImageIO returns 0 for formats without one). Judged by the contents, not the name, so
    /// a multi-page TIFF named .ico gives the page the canvas shows, and an icon named .svg its largest image
    nonisolated static func largestImageIndex(of source: CGImageSource) -> Int {
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        guard let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              ImageFormat.isMultiSizeIcon(type) else { return primary }
        var best = primary
        var bestArea = 0
        for i in 0..<CGImageSourceGetCount(source) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { continue }
            if w * h > bestArea {
                bestArea = w * h
                best = i
            }
        }
        return best
    }

    /// The long side of a thumbnail, in pixels.
    /// Thumbnails in the strip are 84pt squares (74pt for the image without margins), so 200 pixels is enough even on Retina
    static let defaultMaxPixel: CGFloat = 200

    /// Where thumbnails are kept. Total memory is capped, and the oldest are discarded beyond it
    /// (a 200-pixel thumbnail is about 0.1 to 0.16 MB, so more than 1,000 can be kept).
    /// NSCache is safe to use from several threads, so it's nonisolated(unsafe)
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 * 1024 * 1024   // 200 MB
        return cache
    }()

    /// Formats whose thumbnails are made from the full image from the start, without the embedded small image.
    /// For HEIF (including HEIC), AVIF and JPEG XL, making one from the embedded image often fails and logs errors.
    /// On failure it falls back to loading the whole image, which uses more memory and takes longer to draw.
    /// Images embedded in Photoshop (PSD) files are very small and make blurry thumbnails, so these are made from the full image too
    static func makesThumbnailFromImage(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String?,
              let utType = UTType(type) else { return false }
        let fromImage = [UTType.heif, .heic]
            + ["public.avif", "public.jpeg-xl", "com.adobe.photoshop-image"].compactMap { UTType($0) }
        return fromImage.contains { utType.conforms(to: $0) }
    }

    /// Makes a thumbnail with ImageIO: from the small image embedded in the photo where it's usable
    /// (to avoid decoding the whole image), otherwise from the full image.
    /// For an image other than the file's first (a HEIF primary image stored after a smaller one), ImageIO caps the
    /// thumbnail at the first image's size; one that comes back too small is made by reading the image whole
    static func makeThumbnail(from source: CGImageSource, index: Int, maxPixel: CGFloat) -> CGImage? {
        let thumbnail = makeImageIOThumbnail(from: source, index: index, maxPixel: maxPixel)
        guard index != 0, !isCameraRaw(source),
              let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return thumbnail }
        let expected = min(Int(exactly: maxPixel.rounded()) ?? max(w, h), max(w, h))
        if let thumbnail, max(thumbnail.width, thumbnail.height) + 1 >= expected { return thumbnail }
        return CanvasView.laterPrimaryImage(source, index: index,
                                            orientation: props[kCGImagePropertyOrientation] as? Int ?? 1,
                                            length: expected) ?? thumbnail
    }

    /// The thumbnail as ImageIO makes it (see makeThumbnail)
    private static func makeImageIOThumbnail(from source: CGImageSource, index: Int, maxPixel: CGFloat) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        // Options for making it from the full image
        var alwaysOptions = options
        alwaysOptions[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
        alwaysOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true
        // HEIF, AVIF, JPEG XL and PSD often have no usable or too small an embedded image, so make it from the full image from the start
        if makesThumbnailFromImage(source) {
            return CGImageSourceCreateThumbnailAtIndex(source, index, alwaysOptions as CFDictionary)
        }
        // Otherwise use the embedded small image, and make it from the full image if that fails or doesn't fit
        // (too small to look sharp, or a different shape: e.g. a 4:3 one with black bars for a 3:2 photo, or one left from before cropping)
        if let embedded = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
            // Camera RAW would have to be developed in full to make one, which is far too slow, so its embedded image is used as it is
            guard !isCameraRaw(source), let size = orientedPixelSize(of: source, at: index),
                  !isUsableThumbnail(width: embedded.width, height: embedded.height,
                                     imageWidth: size.width, imageHeight: size.height, maxPixel: maxPixel)
            else { return embedded }
            return CGImageSourceCreateThumbnailAtIndex(source, index, alwaysOptions as CFDictionary) ?? embedded
        }
        return CGImageSourceCreateThumbnailAtIndex(source, index, alwaysOptions as CFDictionary)
    }

    static func isCameraRaw(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String?, let utType = UTType(type) else { return false }
        return utType.conforms(to: .rawImage)
    }

    /// The image's size in pixels as shown (width and height swapped for orientations that turn it a quarter turn)
    static func orientedPixelSize(of source: CGImageSource, at index: Int) -> (width: Int, height: Int)? {
        ImageSize.orientedSize(of: source, at: index)
    }

    /// Whether a thumbnail (as shown) fits the image: the same shape (within 2%, or a pixel for very narrow images),
    /// and large enough for the strip
    /// (the strip shows images at 74pt, 148 pixels on Retina, so three quarters of the 200-pixel size is enough;
    /// a typical 160-pixel embedded image is used as it is). Smaller images only need their own size
    static func isUsableThumbnail(width: Int, height: Int, imageWidth: Int, imageHeight: Int,
                                              maxPixel: CGFloat) -> Bool {
        guard width > 0, height > 0, imageWidth > 0, imageHeight > 0 else { return false }
        let needed = min(CGFloat(max(imageWidth, imageHeight)), maxPixel * 0.75)
        guard CGFloat(max(width, height)) >= needed - 2 else { return false }
        // The height expected for its width (or the width for its height), allowing for rounding to whole pixels
        func fits(_ side: Int, expected: CGFloat) -> Bool { abs(CGFloat(side) - expected) <= max(1, expected * 0.02) }
        return fits(height, expected: CGFloat(width) * CGFloat(imageHeight) / CGFloat(imageWidth))
            || fits(width, expected: CGFloat(height) * CGFloat(imageWidth) / CGFloat(imageHeight))
    }

    /// The modification date and file identifier are part of the cache key, so an overwritten or replaced file gets a new thumbnail
    static func thumbnail(for url: URL, modified: Date? = nil, identity: UInt64? = nil,
                          maxPixel: CGFloat = Thumbnailer.defaultMaxPixel) async -> NSImage? {
        let key = ThumbnailKey(url: url, modified: modified, identity: identity).cacheKey
        if let cached = cache.object(forKey: key) { return cached }
        // Don't start loading thumbnails that scrolled out of view quickly
        // (so loading thumbnails scrolled past doesn't get ahead of the ones now visible)
        guard !Task.isCancelled else { return nil }
        let work = Task.detached(priority: .utility) { () -> (image: NSImage, cost: Int)? in
            // If cancelled while waiting its turn, finish without loading
            guard !Task.isCancelled else { return nil }
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = Thumbnailer.makeThumbnail(from: source, index: Thumbnailer.largestImageIndex(of: source),
                                                  maxPixel: maxPixel) {
                // The size in memory (4 bytes per pixel), used for the cache limit
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                return (image, cg.bytesPerRow * cg.height)
            }
            // Formats ImageIO can't handle, such as SVG. Estimate from the size when drawn at the thumbnail size
            guard let image = NSImage(contentsOf: url) else { return nil }
            // A broken SVG can have an infinite or NaN size, which Int(_:) can't convert (it would crash)
            guard let pixels = image.size.integerPixelSize else { return (image, 1) }
            let fitted = ViewerModel.fittedSize(width: Double(pixels.width), height: Double(pixels.height),
                                                maxPixel: maxPixel)
            return (image, fitted.width * fitted.height * 4)
        }
        // If the caller (the thumbnail view) is cancelled, cancel the background loading too
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard let result else { return nil }
        cache.setObject(result.image, forKey: key, cost: result.cost)
        return result.image
    }
}
