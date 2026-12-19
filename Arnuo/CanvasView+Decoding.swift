import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Decoding images for the canvas: pure functions that run off the main actor (ImageIO, NSImage),
/// so loading and prefetching can call them from background tasks
extension CanvasView {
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
    /// ImageIO's primary image is read, not the first one: a HEIF file may store other images before it.
    /// With maxPixel, an image larger than that is read scaled down so its long side is that size.
    /// An animated GIF (its first frame; it's played with ImageIO, like APNG), SVG (ImageIO can't handle it)
    /// and ICO/ICNS (NSImage picks the best of several sizes) are read with NSImage (not scaled down)
    nonisolated static func decodeImage(at url: URL, maxPixel: Int? = nil) -> DecodedImage? {
        let ext = url.pathExtension.lowercased()
        // Opened once: an animated GIF falls through to NSImage below and uses it again
        let source = ImageFormat.decodedWithNSImage.contains(ext) ? nil : CGImageSourceCreateWithURL(url as CFURL, nil)
        if let source,
           // An animated GIF without a .gif extension is read with NSImage too, so it plays the same way as other GIFs
           !isAnimatedGIF(source),
           let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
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
            let primary = CGImageSourceGetPrimaryImageIndex(source)
            var thumbnail = CGImageSourceCreateThumbnailAtIndex(source, primary, options as CFDictionary)
            // ImageIO caps an oriented or size-limited thumbnail of an image other than the first at the first
            // image's size (a HEIF file whose primary image comes after a smaller one): read that one another way
            if primary != 0, let capped = thumbnail, max(capped.width, capped.height) + 1 < length {
                thumbnail = laterPrimaryImage(source, index: primary, orientation: orientation, length: length) ?? capped
            }
            if let cg = thumbnail {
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
        if let source = source ?? CGImageSourceCreateWithURL(url as CFURL, nil), isAnimatedGIF(source) {
            decoded.isAnimated = true
            decoded.frameCount = CGImageSourceGetCount(source)
            decoded.frameDurations = AnimationFrameDecoder.frameDurations(source)
        }
        return decoded
    }

    /// A primary image that isn't the file's first, read whole, turned to its EXIF orientation and scaled so its long
    /// side is at most `length`. ImageIO's thumbnail functions can't be used for it: with the orientation applied or
    /// a size limit, they cap it at the first image's size. Also used for the thumbnails of such images
    nonisolated static func laterPrimaryImage(_ source: CGImageSource, index: Int, orientation: Int,
                                              length: Int) -> CGImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        var result = CIImage(cgImage: image)
        if (2...8).contains(orientation) { result = result.oriented(forExifOrientation: Int32(orientation)) }
        var rect = result.extent
        let longSide = max(rect.width, rect.height)
        if CGFloat(length) < longSide {
            let scale = CGFloat(length) / longSide
            // Clamped first, so the filter doesn't blend the transparent pixels outside the image into its edges;
            // then cut to the whole-pixel size, so no partly covered row or column is left
            result = result.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: 1
            ])
            rect = CGRect(x: (rect.minX * scale).rounded(), y: (rect.minY * scale).rounded(),
                          width: max(1, (rect.width * scale).rounded()), height: max(1, (rect.height * scale).rounded()))
        }
        // An RGB image keeps its color space; others (such as gray) are drawn in sRGB, as RGBA8 needs an RGB space
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return EditRenderer.context.createCGImage(result.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: space)
    }

    /// Loads the preview embedded in a RAW file (the JPEG made by the camera). Much faster than developing.
    /// nil if it isn't RAW, the preview is too small (blurry), or its aspect ratio differs from the original (cropped).
    /// The actual size is the original RAW's, treated as loaded scaled down (zooming in reloads at the original size)
    nonisolated static func decodeRawPreview(at url: URL, maxPixel: Int) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              type.conforms(to: .rawImage),
              let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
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
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary) else { return nil }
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

    /// The minimum long side, in pixels, of an image used as a RAW preview
    nonisolated static let rawPreviewMinimumLength = 1024

    /// The largest image the GPU can handle at once (long side in pixels)
    nonisolated static let maxTextureLength = 16384

    /// The most pixels an SVG is drawn at for the layer (64 MP, 256 MB). Zoomed further in, the drawing is stretched:
    /// drawing it at the full displayed size could take a gigabyte and hold up the window for seconds
    nonisolated static let maxVectorPixels = 64 * 1024 * 1024

    /// Loads an image in the background (so the main thread isn't blocked).
    /// ImageIO may wait on its internal .default work while decoding, so the priority is .medium (equivalent to .default) or lower
    nonisolated static func decodeInBackground(at url: URL, maxPixel: Int?,
                                               priority: TaskPriority) async -> DecodedImage? {
        await inBackground(priority: priority) { decodeImage(at: url, maxPixel: maxPixel) }
    }

    /// Runs work on a background thread. If the caller is cancelled before the work starts, it doesn't run (returns nil).
    /// Work already running finishes (ImageIO can't be stopped midway), but its result is discarded by the caller
    nonisolated static func inBackground<T: Sendable>(priority: TaskPriority,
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
}
