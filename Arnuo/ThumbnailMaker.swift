import CoreGraphics

/// Makes the thumbnails in the editor (small images for each filter or background option).
/// - Requests while a set is being made are handled once it's done, with the latest content (so dragging a slider stays smooth)
/// - Nothing is made again if the content (the base settings and whether a mask is used) is the same as last time
@MainActor
final class ThumbnailMaker<Option: Hashable & Sendable> {
    /// The current edits used to make the thumbnails
    struct Content: Sendable {
        /// The source image (the original, scaled down for display)
        let source: SendableImage
        /// The current settings, without the item that differs per thumbnail
        let base: EditSettings
        /// The mask of the people and objects in the photo (nil when not used)
        let mask: SendableImage?
        /// The Auto Enhance analysis result (if known; otherwise each thumbnail is analyzed)
        var enhancement: AutoEnhancement?
    }

    /// Returns the current edits. nil if thumbnails can't be made yet (e.g. before the image is loaded)
    private let content: @MainActor () -> Content?
    /// Makes a thumbnail for each option from the scaled-down image (runs on a background thread)
    private let render: @Sendable (CGImage, Content) -> [Option: SendableImage]
    /// Reports the finished thumbnails
    private let publish: @MainActor ([Option: CGImage]) -> Void

    private var isNeeded = false
    private var isMaking = false
    private var made: (settings: EditSettings, hasMask: Bool, hasEnhancement: Bool)?

    init(content: @escaping @MainActor () -> Content?,
         render: @escaping @Sendable (CGImage, Content) -> [Option: SendableImage],
         publish: @escaping @MainActor ([Option: CGImage]) -> Void) {
        self.content = content
        self.render = render
        self.publish = publish
    }

    /// Makes the thumbnails again with the current edits. If a set is being made, makes it once more with the latest content when done
    func request() {
        isNeeded = true
        guard !isMaking else { return }
        make()
    }

    private func make() {
        guard isNeeded, let content = content() else { return }
        isNeeded = false
        let hasMask = content.mask != nil
        // Made again once the preview's Auto Enhance analysis is known (until then they're analyzed on their own)
        let hasEnhancement = content.enhancement != nil
        if let made, made.settings == content.base, made.hasMask == hasMask, made.hasEnhancement == hasEnhancement { return }
        isMaking = true
        let render = render
        let maxPixel = Self.sourcePixels(crop: content.base.crop)
        Task { [weak self] in
            let images = await Task.detached(priority: .utility) { () -> [Option: SendableImage] in
                guard let small = ViewerModel.scaled(content.source.cgImage, maxPixel: maxPixel) else { return [:] }
                return render(small, content)
            }.value
            guard let self else { return }
            self.isMaking = false
            self.made = (content.base, hasMask, hasEnhancement)
            self.publish(images.mapValues(\.cgImage))
            if self.isNeeded { self.make() }
        }
    }

    /// The long side, in pixels, of the image the thumbnails are made from.
    /// The smaller the crop, the larger the source image, so cropped thumbnails aren't coarse
    private nonisolated static func sourcePixels(crop: CGRect) -> Int {
        let longestCrop = max(crop.width, crop.height, 0.1)
        return Int(min(240 / longestCrop, CGFloat(EditSession.previewPixelLength)))
    }
}
