import AppKit
import SwiftUI

// MARK: - Editing state

/// The state while editing one image. Redraws the result right away using the image scaled down for display
@MainActor
final class EditSession: ObservableObject {
    let url: URL
    /// Keeps the original file open (so the copy can be saved even if it's renamed or deleted while editing)
    let original: OriginalFile
    /// The edits when editing started (what Reset goes back to)
    let initialSettings: EditSettings

    @Published var settings: EditSettings {
        didSet {
            guard settings != oldValue else { return }
            scheduleRender()
            // When settings change on a tab that shows thumbnails (filter intensity, blur strength, color and so on), update the thumbnails
            if tab == .filter { scheduleFilterThumbnails() }
            if tab == .background { scheduleBackgroundThumbnails() }
        }
    }
    @Published var tab: EditTab = .crop {
        didSet { if tab != oldValue { scheduleRender() } }
    }
    /// The image to show (uncropped on the Crop & Rotate tab)
    @Published private(set) var preview: CGImage?
    /// The geometry the preview was drawn with. Rendering takes a moment, so right after cropping or rotating
    /// the preview can still show the previous geometry; markup is placed on what's actually shown
    @Published private(set) var previewGeometry: PreviewGeometry?

    /// The crop, rotation, flips and straightening an image is drawn with
    struct PreviewGeometry: Equatable {
        /// Which part of the uncropped image is shown
        var crop: CGRect
        var quarterTurns: Int
        var flipHorizontal: Bool
        var flipVertical: Bool
        var straighten: Double

        /// Whether the image is turned the same way (only the crop may differ)
        func isOriented(like other: PreviewGeometry) -> Bool {
            isTurned(like: other) && straighten == other.straighten
        }

        /// Whether the image is turned and flipped the same way (the straightening may differ)
        func isTurned(like other: PreviewGeometry) -> Bool {
            quarterTurns == other.quarterTurns && flipHorizontal == other.flipHorizontal
                && flipVertical == other.flipVertical
        }
    }

    /// The geometry the preview has once the current edits are drawn
    var currentGeometry: PreviewGeometry {
        PreviewGeometry(crop: tab == .crop ? CGRect(x: 0, y: 0, width: 1, height: 1) : settings.crop,
                        quarterTurns: settings.quarterTurns, flipHorizontal: settings.flipHorizontal,
                        flipVertical: settings.flipVertical, straighten: settings.straighten)
    }

    /// Whether the preview is turned as the current edits are (markup can be drawn on it)
    var isPreviewOriented: Bool {
        previewGeometry?.isOriented(like: currentGeometry) ?? false
    }
    /// Whether the preview is turned and flipped as the current edits are (the crop frame can be placed on it;
    /// straightening turns the image within the same frame, so the frame stays while the angle changes)
    var isPreviewTurned: Bool {
        previewGeometry?.isTurned(like: currentGeometry) ?? false
    }
    /// The filter thumbnails (small images)
    @Published private(set) var filterThumbnails: [EditFilter: CGImage] = [:]
    /// The background option thumbnails (small images). Only As Is until the people and objects are found
    @Published private(set) var backgroundThumbnails: [BackgroundMode: CGImage] = [:]
    /// Whether the background thumbnails were requested (if before the image loaded, they're made once it loads)
    private var wantsBackgroundThumbnails = false
    /// Makes the filter thumbnails. To match the preview, each filter is applied to the current edits
    /// (crop, rotation, adjustments, markup, background and filter intensity)
    private lazy var filterThumbnailMaker = ThumbnailMaker<EditFilter>(
        content: { [weak self] in
            guard let self, let source = self.source else { return nil }
            let base = self.settings.withFilter(.original)
            // When changing the background, also use the mask of the people and objects (remade once it's found)
            // The Auto Enhance analysis result doesn't depend on the filter
            return .init(source: source, base: base, mask: base.background == .none ? nil : self.subjectMask,
                         enhancement: self.currentAutoEnhancement)
        },
        render: { small, content in
            var result: [EditFilter: SendableImage] = [:]
            // Until the preview's analysis is known, analyze once for all the filters (it doesn't depend on the filter)
            let enhancement = content.enhancement ?? (content.base.autoEnhance
                ? EditRenderer.analyzeAutoEnhancement(small, content.base, mask: content.mask?.cgImage) : nil)
            for filter in EditFilter.allCases {
                result[filter] = EditRenderer.render(small, content.base.withFilter(filter), mask: content.mask?.cgImage,
                                                     enhancement: enhancement).map(SendableImage.init)
            }
            return result
        },
        publish: { [weak self] in self?.filterThumbnails = $0 })

    /// Makes the background thumbnails. To match the preview, each background option is applied to the current edits
    /// (crop, rotation, adjustments, filter, markup, blur strength and replacement color).
    /// Without a mask yet, or if none was found, only As Is is made
    private lazy var backgroundThumbnailMaker = ThumbnailMaker<BackgroundMode>(
        content: { [weak self] in
            guard let self, let source = self.source else { return nil }
            return .init(source: source, base: self.settings.withoutBackground, mask: self.subjectMask)
        },
        render: { small, content in
            var result: [BackgroundMode: SendableImage] = [:]
            for mode in BackgroundMode.allCases where mode == .none || content.mask != nil {
                var settings = content.base
                settings.background = mode
                result[mode] = EditRenderer.render(small, settings, mask: content.mask?.cgImage).map(SendableImage.init)
            }
            return result
        },
        publish: { [weak self] in self?.backgroundThumbnails = $0 })
    /// Whether the image couldn't be loaded
    @Published private(set) var failedToLoad = false
    /// Whether the edited image is being saved (no editing meanwhile)
    @Published var isSaving = false

    // The markup tool (part of the screen state, not of the edits)
    @Published var markupTool: MarkupTool = .pen
    @Published var markupColor: RGBColor = .red
    /// The line width (1 to 10)
    @Published var markupSize: Double = 4
    /// The stroke being drawn (added to the edits when finished)
    @Published private(set) var currentStroke: MarkupStroke?
    /// The eraser's previous position while dragging (nil when not erasing)
    private var lastEraserPoint: CGPoint?

    /// The state of finding the people and objects in the photo
    enum SubjectState { case notStarted, detecting, ready, notFound }
    @Published private(set) var subjectState: SubjectState = .notStarted
    private var subjectMask: SendableImage?
    /// The people and objects found in the preview (used when saving if they aren't found in the full-size image)
    var previewSubjectMask: SendableImage? { subjectMask }

    /// Whether saving waits for the people and objects to be found in the preview, for a background change.
    /// Saving meanwhile would find them only in the full-size image, and could save a background the preview didn't show
    var isWaitingForSubject: Bool {
        settings.background != .none && subjectState == .detecting
    }

    /// Whether the preview is drawn uncropped (the crop frame is placed on it). Right after switching to the Crop & Rotate tab,
    /// the preview can still be the cropped one for a moment
    var isPreviewUncropped: Bool {
        previewGeometry?.crop == CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// The edits to save. The background is saved as shown in the preview.
    /// A stroke still being drawn isn't included; call endMarkup() first to add it
    var settingsForSaving: EditSettings {
        Self.settingsForSaving(settings, subjectNotFound: subjectState == .notFound)
    }

    /// The edits to save: when no people or objects were found in the preview, the background is left unchanged,
    /// as the preview showed it (the full-size image might find some and change a background the user never saw)
    nonisolated static func settingsForSaving(_ settings: EditSettings, subjectNotFound: Bool) -> EditSettings {
        guard subjectNotFound, settings.background != .none else { return settings }
        var saved = settings
        saved.background = .none
        return saved
    }
    /// The Auto Enhance analysis result, the settings it was made with (autoEnhanceAnalysisKey) and whether there was a mask.
    /// While the settings are the same, moving a slider doesn't analyze again
    private var autoEnhancement: (key: EditSettings, hasMask: Bool, value: AutoEnhancement)?

    /// The Auto Enhance analysis result usable with the current settings (nil if it needs to be analyzed again)
    var currentAutoEnhancement: AutoEnhancement? {
        guard let autoEnhancement, autoEnhancement.key == settings.autoEnhanceAnalysisKey,
              autoEnhancement.hasMask == (subjectMask != nil) else { return nil }
        return autoEnhancement.value
    }

    /// The original image scaled down for display
    private var source: SendableImage?
    /// The original's size in pixels (with the EXIF orientation applied). The crop is kept relative to the image and
    /// applied to the full-size image when saving, so aspect ratios are worked out from this size: the preview's
    /// rounded size can be off for very wide or tall images (a square crop of a 30000×1000 panorama saved as 998×1000)
    private var originalSize: CGSize?
    private var isRendering = false
    private var needsRender = false

    /// The long side, in pixels, of the image for display
    nonisolated static let previewPixelLength = 2048

    /// Whether there are edits. A stroke still being drawn counts (its drag may not have ended, e.g. when
    /// the window lost focus, and it's added to the edits when saving)
    var hasChanges: Bool { settings != initialSettings || currentStroke != nil }

    /// The format matching the original, found when editing starts
    /// (so it's still suggested if the original is moved to the Trash or deleted while editing)
    let originalFormat: ExportFormat

    init(url: URL, quarterTurns: Int) {
        self.url = url
        originalFormat = ExportFormat.matching(url)
        original = OriginalFile(url: url)
        var initial = EditSettings()
        initial.quarterTurns = normalizedTurns(quarterTurns)
        initialSettings = initial
        settings = initial
        load()
    }

    private func load() {
        let url = url
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> (image: SendableImage, size: CGSize)? in
                guard let decoded = CanvasView.decodeImage(at: url, maxPixel: EditSession.previewPixelLength),
                      // Formats read with NSImage (SVG, ICO, an animated GIF) aren't scaled down when decoded, so make them the preview size here
                      let cgImage = decoded.processingImage(maxPixel: EditSession.previewPixelLength) else { return nil }
                return (SendableImage(cgImage: cgImage), decoded.size)
            }.value
            guard let self else { return }
            guard let loaded else {
                self.failedToLoad = true
                return
            }
            // On a disk that can be ejected, copy the original aside in the background, so an eject needn't wait for it.
            // Started only now, so reading it doesn't slow down loading the preview from the same disk
            // (and not if the image can't be read: nothing can be saved from it then)
            self.original.prepareForEject()
            self.source = loaded.image
            // A broken size (e.g. an SVG's) is left out: the preview's size is used then
            let size = loaded.size
            if size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 { self.originalSize = size }
            // An aspect ratio chosen before the image loaded was fitted to a square; fit it to the image now
            self.applyAspect()
            self.scheduleRender()
            self.scheduleFilterThumbnails()
            if self.wantsBackgroundThumbnails { self.prepareBackgroundThumbnails() }
        }
    }

    /// Redraws when the edits change. If drawing, draws once more with the latest edits when done
    private func scheduleRender() {
        needsRender = true
        guard !isRendering else { return }
        startRender()
    }

    private func startRender() {
        guard let source, needsRender else { return }
        needsRender = false
        isRendering = true
        let settings = settings
        let applyCrop = tab != .crop
        let geometry = currentGeometry
        let mask = subjectMask
        let cached = currentAutoEnhancement
        Task { [weak self] in
            let (rendered, enhancement) = await Task.detached(priority: .userInitiated) {
                () -> (SendableImage?, AutoEnhancement?) in
                // Analyze Auto Enhance only when the settings that affect the analysis change
                var enhancement = cached
                if settings.autoEnhance, enhancement == nil {
                    enhancement = EditRenderer.analyzeAutoEnhancement(source.cgImage, settings, mask: mask?.cgImage)
                }
                // Markup strokes are drawn on screen (so they look the same as the stroke being drawn)
                let image = EditRenderer.render(source.cgImage, settings, applyCrop: applyCrop,
                                                mask: mask?.cgImage, drawsMarkup: false,
                                                enhancement: enhancement).map(SendableImage.init)
                return (image, enhancement)
            }.value
            guard let self else { return }
            self.isRendering = false
            if let enhancement, cached == nil {
                self.autoEnhancement = (settings.autoEnhanceAnalysisKey, mask != nil, enhancement)
                // Filter thumbnails made before this was known analyzed on their own: make them with this one
                if self.tab == .filter { self.scheduleFilterThumbnails() }
            }
            if let rendered {
                self.preview = rendered.cgImage
                self.previewGeometry = geometry
            }
            if self.needsRender { self.startRender() }
        }
    }

    /// Makes the filter thumbnails again with the current edits (e.g. when the Filter tab is shown).
    /// If a set is being made, makes it once more with the latest content when done
    func scheduleFilterThumbnails() {
        filterThumbnailMaker.request()
    }

    // MARK: Actions

    func reset() {
        // A stroke still being drawn (its drag didn't end) is dropped too
        currentStroke = nil
        lastEraserPoint = nil
        settings = initialSettings
    }

    /// Width ÷ height of the image after rotating and flipping (from the original's size)
    var geometryAspect: CGFloat { geometryAspect(of: settings) }

    /// Width ÷ height of the image after the rotation in the given edits
    private func geometryAspect(of settings: EditSettings) -> CGFloat {
        guard let source else { return 1 }
        let w = originalSize?.width ?? CGFloat(source.cgImage.width)
        let h = originalSize?.height ?? CGFloat(source.cgImage.height)
        guard w > 0, h > 0 else { return 1 }
        return settings.quarterTurns % 2 == 0 ? w / h : h / w
    }

    // Rotating and flipping change several edits together (the crop, the angle and the markup with the image).
    // They're changed on a copy and set at once, so a preview is never drawn with only some of them changed

    /// Rotates the image as shown by quarter turns (positive is clockwise)
    func rotate(by delta: Int) {
        endMarkup()   // A stroke whose drag didn't end turns with the image too
        var edited = settings
        // The rotation is applied before the flips. With exactly one flip, turning the unflipped image clockwise
        // turns the shown (flipped) image counterclockwise, so turn it the other way
        let turns = edited.flipHorizontal != edited.flipVertical ? -delta : delta
        edited.quarterTurns = normalizedTurns(edited.quarterTurns + turns)
        // Rotate the markup strokes with the image
        Self.transformStrokes(in: &edited) { EditRenderer.rotatedPoint($0, clockwiseTurns: delta) }
        resetCropToAspect(&edited)
        settings = edited
    }

    func flipHorizontally() {
        endMarkup()
        var edited = settings
        edited.flipHorizontal.toggle()
        Self.mirrorStraighten(&edited)
        // Flip the crop rectangle and the markup strokes with the image
        edited.crop.origin.x = 1 - edited.crop.maxX
        Self.transformStrokes(in: &edited) { CGPoint(x: 1 - $0.x, y: $0.y) }
        settings = edited
    }

    func flipVertically() {
        endMarkup()
        var edited = settings
        edited.flipVertical.toggle()
        Self.mirrorStraighten(&edited)
        edited.crop.origin.y = 1 - edited.crop.maxY
        Self.transformStrokes(in: &edited) { CGPoint(x: $0.x, y: 1 - $0.y) }
        settings = edited
    }

    /// Changes the straightening angle. The markup strokes are kept on the same part of the image:
    /// they're stored relative to the straightened image, so they turn (and scale, as the image is enlarged to hide the corners) with it
    func setStraighten(_ angle: Double) {
        let old = settings.straighten
        guard angle != old else { return }
        endMarkup()
        if !settings.strokes.isEmpty {
            // The image before straightening, with height 1 (the shape matters, not the size)
            let w = geometryAspect, h: CGFloat = 1
            func enlargement(_ degrees: Double) -> CGFloat {
                let radians = CGFloat(degrees) * .pi / 180
                let c = abs(cos(radians)), s = abs(sin(radians))
                return max((w * c + h * s) / w, (w * s + h * c) / h)
            }
            let scale = enlargement(angle) / enlargement(old)
            // Positive angles turn clockwise. With y pointing up, turning by (old - new) counterclockwise moves a point
            // from where the old angle put it to where the new one does
            let theta = CGFloat(old - angle) * .pi / 180
            let cosT = cos(theta), sinT = sin(theta)
            var edited = settings
            Self.transformStrokes(in: &edited) { point in
                let dx = (point.x - 0.5) * w
                let dy = (0.5 - point.y) * h
                let rx = (dx * cosT - dy * sinT) * scale
                let ry = (dx * sinT + dy * cosT) * scale
                return CGPoint(x: 0.5 + rx / w, y: 0.5 - ry / h)
            }
            edited.strokes = edited.strokes.map { stroke in
                var stroke = stroke
                stroke.width *= Double(scale)
                return stroke
            }
            edited.straighten = angle
            settings = edited
            return
        }
        settings.straighten = angle
    }

    /// The straightening is applied after the flips, so flipping the shown image turns its angle the other way
    /// (without this, the tilt would be reversed and the markup and crop wouldn't line up with the image)
    private static func mirrorStraighten(_ settings: inout EditSettings) {
        if settings.straighten != 0 { settings.straighten = -settings.straighten }
    }

    func setAspect(_ aspect: CropAspect) {
        var edited = settings
        edited.aspect = aspect
        applyAspect(&edited)
        settings = edited
    }

    func togglePortrait() {
        var edited = settings
        edited.portrait.toggle()
        applyAspect(&edited)
        settings = edited
    }

    /// Sets the crop rectangle again to fit the aspect ratio (does nothing if free)
    private func applyAspect() {
        var edited = settings
        applyAspect(&edited)
        settings = edited
    }

    private func applyAspect(_ settings: inout EditSettings) {
        guard let ratio = cropRatio(of: settings) else { return }
        settings.crop = EditRenderer.cropRect(ratio: ratio, imageAspect: geometryAspect(of: settings), around: settings.crop)
    }

    /// Resets the crop rectangle to the whole image, e.g. after rotating (fitting the aspect ratio if one is chosen)
    private func resetCropToAspect(_ settings: inout EditSettings) {
        settings.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        applyAspect(&settings)
    }

    private static func transformStrokes(in settings: inout EditSettings, _ transform: (CGPoint) -> CGPoint) {
        guard !settings.strokes.isEmpty else { return }
        settings.strokes = settings.strokes.map { stroke in
            var stroke = stroke
            stroke.points = stroke.points.map(transform)
            return stroke
        }
    }

    // MARK: Markup

    /// The line width for the current tool and size (relative to the long side)
    var currentStrokeWidth: Double {
        markupTool == .highlighter ? markupSize * 0.005 : markupSize * 0.0015
    }

    /// Draws a stroke (called while dragging). With the eraser, erases the strokes at that point
    /// - Parameter point: Relative to the uncropped image
    func drawMarkup(at point: CGPoint) {
        if markupTool == .eraser {
            // Erase along the line from the previous position too, so a quick sweep doesn't jump over strokes
            eraseStrokes(from: lastEraserPoint ?? point, to: point)
            lastEraserPoint = point
            return
        }
        if currentStroke == nil {
            currentStroke = MarkupStroke(tool: markupTool, color: markupColor, width: currentStrokeWidth, points: [point])
        } else {
            currentStroke?.points.append(point)
        }
    }

    /// Adds the finished stroke to the edits
    func endMarkup() {
        lastEraserPoint = nil
        guard let stroke = currentStroke else { return }
        currentStroke = nil
        settings.strokes.append(stroke)
    }

    /// Removes the last stroke
    func undoStroke() {
        endMarkup()   // A stroke whose drag didn't end is the last one
        guard !settings.strokes.isEmpty else { return }
        settings.strokes.removeLast()
    }

    func clearMarkup() {
        currentStroke = nil
        lastEraserPoint = nil
        settings.strokes = []
    }

    /// Erases the strokes touching the eraser's path from one position to the next
    private func eraseStrokes(from start: CGPoint, to end: CGPoint) {
        // Compare distances with the long side as 1, evening out the different horizontal and vertical scales
        let aspect = geometryAspect
        let scale = CGSize(width: aspect >= 1 ? 1 : aspect, height: aspect >= 1 ? 1 / aspect : 1)
        let remaining = settings.strokes.filter {
            !Self.eraser(from: start, to: end, touches: $0, radius: Self.eraserRadius, scale: scale)
        }
        if remaining.count != settings.strokes.count { settings.strokes = remaining }
    }

    /// The eraser's radius (relative to the long side)
    nonisolated static let eraserRadius: CGFloat = 0.015

    /// Whether the eraser moving from start to end touches the stroke. Measures the distance to the lines
    /// between the stroke's points, not only to the points (a quick stroke has its points far apart)
    /// (internal so tests can use it)
    nonisolated static func eraser(from start: CGPoint, to end: CGPoint, touches stroke: MarkupStroke,
                                   radius: CGFloat, scale: CGSize) -> Bool {
        func scaled(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale.width, y: p.y * scale.height) }
        let reach = radius + CGFloat(stroke.width) / 2
        let a = scaled(start), b = scaled(end)
        let points = stroke.points.map(scaled)
        guard let first = points.first else { return false }
        if points.count == 1 { return distance(from: first, toSegment: a, b) < reach }
        return zip(points, points.dropFirst()).contains { p, q in
            segmentDistance(a, b, p, q) < reach
        }
    }

    /// The shortest distance between two line segments
    nonisolated private static func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat {
            (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x)
        }
        // They cross
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        return min(distance(from: a, toSegment: c, d), distance(from: b, toSegment: c, d),
                   distance(from: c, toSegment: a, b), distance(from: d, toSegment: a, b))
    }

    /// The shortest distance from a point to a line segment
    nonisolated private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Background

    func setBackground(_ mode: BackgroundMode) {
        // Do nothing if the value is the same. The option buttons (radio buttons) may write the current value back
        // while being drawn, and changing the settings each time would be a change during a view update
        guard settings.background != mode else { return }
        settings.background = mode
        if mode != .none { detectSubjectIfNeeded() }
    }

    /// Prepares the background thumbnails (when the Background tab is shown).
    /// They need the mask of the people and objects, so start finding it if that hasn't started
    func prepareBackgroundThumbnails() {
        wantsBackgroundThumbnails = true
        guard source != nil else { return }
        detectSubjectIfNeeded()
        scheduleBackgroundThumbnails()
    }

    /// Makes the background thumbnails again with the current edits. If a set is being made, makes it once more with the latest content when done
    private func scheduleBackgroundThumbnails() {
        guard wantsBackgroundThumbnails else { return }
        backgroundThumbnailMaker.request()
    }

    /// Finds the people and objects in the photo if not done yet (only when changing the background, since it takes time)
    private func detectSubjectIfNeeded() {
        guard subjectState == .notStarted, let source else { return }
        subjectState = .detecting
        Task { [weak self] in
            let mask = await Task.detached(priority: .userInitiated) { () -> SendableImage? in
                SubjectMask.make(for: source.cgImage).map(SendableImage.init)
            }.value
            guard let self else { return }
            self.subjectMask = mask
            self.subjectState = mask == nil ? .notFound : .ready
            self.scheduleRender()
            self.scheduleFilterThumbnails()
            self.scheduleBackgroundThumbnails()
        }
    }

    /// The current aspect ratio (width ÷ height in pixels). nil if free
    var currentCropRatio: CGFloat? { cropRatio(of: settings) }

    private func cropRatio(of settings: EditSettings) -> CGFloat? {
        guard let ratio = settings.aspect.ratio(original: geometryAspect(of: settings)) else { return nil }
        // Original follows the image's own orientation (a portrait image is cropped in portrait)
        if settings.aspect == .original { return ratio }
        return settings.portrait ? 1 / ratio : ratio
    }
}

private extension EditSettings {
    /// The settings with only the background set to As Is (the base for the background thumbnails)
    var withoutBackground: EditSettings {
        var settings = self
        settings.background = .none
        return settings
    }

    /// The settings with only the filter changed (for the filter thumbnails)
    func withFilter(_ filter: EditFilter) -> EditSettings {
        var settings = self
        settings.filter = filter
        return settings
    }
}
