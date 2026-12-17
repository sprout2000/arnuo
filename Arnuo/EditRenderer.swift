import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

// MARK: - Rendering (Core Image)

/// Applies the edits to an image. The same processing is used for the small preview and for the full-size image when saving
enum EditRenderer {
    /// Used for Core Image rendering (on the GPU; CIContext is safe to use from several threads)
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// Makes the edited image
    /// - Parameter applyCrop: Whether to crop (on the Crop & Rotate tab, the frame is drawn over the uncropped image)
    /// - Parameters:
    ///   - mask: The people and objects in the photo (white). Used to blur, remove or replace the background
    ///   - drawsMarkup: Whether to draw the markup strokes into the image (the editor draws them on screen instead)
    ///   - enhancement: The Auto Enhance analysis result. If nil and Auto Enhance is on, it's analyzed here
    static func render(_ source: CGImage, _ settings: EditSettings, applyCrop: Bool = true,
                       mask: CGImage? = nil, drawsMarkup: Bool = true,
                       enhancement: AutoEnhancement? = nil) -> CGImage? {
        var image = backgroundApplied(CIImage(cgImage: source), settings, mask: mask)
        image = geometry(image, settings)
        image = autoEnhanced(image, settings, enhancement: enhancement)
        let geometrySize = image.extent.size
        if applyCrop { image = cropped(image, to: settings.crop) }
        image = colorAdjusted(image, settings)
        image = sharpened(image, settings, longestSide: max(geometrySize.width, geometrySize.height))
        image = filtered(image, settings)
        image = vignetted(image, settings)
        // Keep more than 8 bits per channel (16-bit PNG and TIFF) when the source has them
        guard let rendered = context.createCGImage(image, from: image.extent, format: source.hasDeepColor ? .RGBA16 : .RGBA8,
                                                   colorSpace: source.drawingColorSpace)
        else { return nil }
        guard drawsMarkup, !settings.strokes.isEmpty else { return rendered }
        return drawStrokes(settings.strokes, on: rendered,
                           crop: applyCrop ? settings.crop : CGRect(x: 0, y: 0, width: 1, height: 1),
                           geometrySize: geometrySize)
    }

    /// Blurs, removes or replaces the background (the people and objects in the photo are kept as they are)
    static func backgroundApplied(_ input: CIImage, _ settings: EditSettings, mask: CGImage?) -> CIImage {
        guard settings.background != .none, let mask else { return input }
        var maskImage = CIImage(cgImage: mask)
        // If the mask's size differs, scale it to the image
        let sx = input.extent.width / maskImage.extent.width
        let sy = input.extent.height / maskImage.extent.height
        if sx != 1 || sy != 1 {
            maskImage = maskImage.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        let backgroundImage: CIImage
        switch settings.background {
        case .none:
            return input
        case .blur:
            // The blur strength is relative to the image's long side (so the small preview and the saved copy look the same)
            let longest = max(input.extent.width, input.extent.height)
            let sigma = Double(longest) * 0.02 * settings.backgroundBlur / 100
            guard sigma > 0.1 else { return input }
            backgroundImage = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        case .remove:
            backgroundImage = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: input.extent)
        case .color:
            let c = settings.backgroundColor
            backgroundImage = CIImage(color: CIColor(red: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue)))
                .cropped(to: input.extent)
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = input
        blend.backgroundImage = backgroundImage
        blend.maskImage = maskImage
        return blend.outputImage?.cropped(to: input.extent) ?? input
    }

    /// Draws the markup strokes into the image
    /// - Parameters:
    ///   - crop: The cropped area of the image (relative)
    ///   - geometrySize: The size of the uncropped image (used for the line width)
    static func drawStrokes(_ strokes: [MarkupStroke], on image: CGImage, crop: CGRect, geometrySize: CGSize) -> CGImage? {
        let width = image.width
        let height = image.height
        guard crop.width > 0, crop.height > 0,
              let context = image.makeBitmapContext(width: width, height: height) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let longest = max(geometrySize.width, geometrySize.height)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes where !stroke.points.isEmpty {
            let points = stroke.points.map { p in
                // The position in the cropped image (CGContext's origin is at the bottom left)
                CGPoint(x: (p.x - crop.minX) / crop.width * CGFloat(width),
                        y: CGFloat(height) - (p.y - crop.minY) / crop.height * CGFloat(height))
            }
            let c = stroke.color
            context.saveGState()
            context.setBlendMode(stroke.tool == .highlighter ? .multiply : .normal)
            // The colors are sRGB. Give the color space too: the bitmap is in the image's color space (e.g. Display P3),
            // where the same numbers would be a different color
            context.setStrokeColor(CGColor(srgbRed: CGFloat(c.red), green: CGFloat(c.green), blue: CGFloat(c.blue),
                                           alpha: CGFloat(stroke.opacity)))
            context.setLineWidth(max(1, CGFloat(stroke.width) * longest))
            context.beginPath()
            context.move(to: points[0])
            // Draw a single point as a dot
            for point in points.dropFirst() { context.addLine(to: point) }
            if points.count == 1 { context.addLine(to: points[0]) }
            context.strokePath()
            context.restoreGState()
        }
        return context.makeImage() ?? image
    }

    /// Rotates a relative position with the image, 90° to the right per turn (to the left if negative)
    static func rotatedPoint(_ point: CGPoint, clockwiseTurns: Int) -> CGPoint {
        var p = point
        for _ in 0..<(((clockwiseTurns % 4) + 4) % 4) {
            p = CGPoint(x: 1 - p.y, y: p.x)
        }
        return p
    }

    /// The rotated, flipped and straightened image (before cropping), moved so its origin is at the bottom left
    static func geometry(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        var image = normalized(input.oriented(orientations[((settings.quarterTurns % 4) + 4) % 4]))
        if settings.flipHorizontal { image = normalized(image.oriented(.upMirrored)) }
        if settings.flipVertical { image = normalized(image.oriented(.downMirrored)) }
        if settings.straighten != 0 {
            // After rotating, enlarge so no empty corners show, then crop to the original size
            let w = image.extent.width
            let h = image.extent.height
            let angle = CGFloat(settings.straighten) * .pi / 180
            let c = abs(cos(angle))
            let s = abs(sin(angle))
            let scale = max((w * c + h * s) / w, (w * s + h * c) / h)
            // In Core Image the origin is at the bottom left and positive angles are counterclockwise, so invert the angle for clockwise
            let transform = CGAffineTransform(translationX: w / 2, y: h / 2)
                .rotated(by: -angle)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -w / 2, y: -h / 2)
            image = image.clampedToExtent().transformed(by: transform)
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return image
    }

    /// Crops (the rectangle is relative, with the origin at the top left).
    /// The size and the position are rounded to whole pixels separately: rounding the edges outward would make a crop
    /// that was moved off whole pixels a pixel wider or taller, and the saved copy would lose its exact aspect ratio
    static func cropped(_ image: CIImage, to crop: CGRect) -> CIImage {
        let w = image.extent.width
        let h = image.extent.height
        // At least a pixel, so a crop under half a pixel on a tiny image or preview still crops
        let width = min(max((crop.width * w).rounded(), 1), w)
        let height = min(max((crop.height * h).rounded(), 1), h)
        let x = min(max((crop.minX * w).rounded(), 0), w - width)
        let y = min(max(((1 - crop.maxY) * h).rounded(), 0), h - height)
        let rect = CGRect(x: image.extent.minX + x, y: image.extent.minY + y, width: width, height: height)
            .intersection(image.extent)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return image }
        return normalized(image.cropped(to: rect))
    }

    /// Auto Enhance. Lets Core Image analyze the image and choose filters that adjust brightness, color, vibrance and so on
    /// (the whole uncropped image is analyzed, so the result is the same on every tab)
    static func autoEnhanced(_ input: CIImage, _ settings: EditSettings,
                             enhancement: AutoEnhancement? = nil) -> CIImage {
        guard settings.autoEnhance else { return input }
        return (enhancement ?? AutoEnhancement.analyze(input)).apply(to: input)
    }

    /// Runs the Auto Enhance analysis (on the image after the background handling, rotation, flipping and straightening).
    /// The result can be reused as long as settings.autoEnhanceAnalysisKey and the mask don't change
    static func analyzeAutoEnhancement(_ source: CGImage, _ settings: EditSettings,
                                       mask: CGImage?) -> AutoEnhancement {
        let image = geometry(backgroundApplied(CIImage(cgImage: source), settings, mask: mask), settings)
        return AutoEnhancement.analyze(image)
    }

    /// Light and color adjustments
    static func colorAdjusted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        var image = input
        if settings.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(settings.exposure / 50)              // ±2 EV
            image = filter.outputImage ?? image
        }
        if settings.highlights < 0 || settings.shadows != 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.highlightAmount = Float(1 + min(0, settings.highlights) / 100)   // Darken: 1 → 0
            filter.shadowAmount = Float(settings.shadows / 100)                     // -1 to 1
            image = filter.outputImage ?? image
        }
        if settings.highlights > 0 {
            // Lift the bright areas
            let t = CGFloat(settings.highlights / 100)
            let filter = CIFilter.toneCurve()
            filter.inputImage = image
            filter.point0 = CGPoint(x: 0, y: 0)
            filter.point1 = CGPoint(x: 0.25, y: 0.25)
            filter.point2 = CGPoint(x: 0.5, y: 0.5 + 0.04 * t)
            filter.point3 = CGPoint(x: 0.75, y: 0.75 + 0.12 * t)
            filter.point4 = CGPoint(x: 1, y: 1)
            image = filter.outputImage ?? image
        }
        if settings.brightness != 0 || settings.contrast != 0 || settings.saturation != 0 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.brightness = Float(settings.brightness / 400)      // ±0.25
            filter.contrast = Float(1 + settings.contrast / 200)      // 0.5 to 1.5
            filter.saturation = Float(1 + settings.saturation / 100)  // 0 to 2
            image = filter.outputImage ?? image
        }
        if settings.warmth != 0 || settings.tint != 0 {
            // Treating the photo's white as lit by a higher color temperature makes it warmer (more yellow)
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = image
            filter.neutral = CIVector(x: 6500 + CGFloat(settings.warmth) * 30, y: CGFloat(settings.tint))
            filter.targetNeutral = CIVector(x: 6500, y: 0)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }

    /// Sharpness. Positive values sharpen edges, negative values soften (blur) the image.
    /// The strength is relative to the image's long side (so the small preview and the saved copy look the same)
    /// - Parameter longestSide: The long side of the uncropped image (so cropping doesn't change the strength)
    static func sharpened(_ input: CIImage, _ settings: EditSettings, longestSide: CGFloat) -> CIImage {
        guard settings.sharpness != 0 else { return input }
        let amount = settings.sharpness / 100
        if amount > 0 {
            let filter = CIFilter.unsharpMask()
            filter.inputImage = input
            filter.radius = Float(longestSide * 0.0015)   // About 3 pixels at 2048 pixels
            filter.intensity = Float(amount * 1.5)
            return filter.outputImage?.cropped(to: input.extent) ?? input
        }
        let sigma = Double(longestSide) * 0.002 * -amount    // Up to about 4 pixels at 2048 pixels
        guard sigma > 0.1 else { return input }
        return input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
    }

    /// The filter. If the intensity is below 1, it's blended with the original image
    static func filtered(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard let name = settings.filter.filterName, settings.filterIntensity > 0,
              let filter = CIFilter(name: name) else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return input }
        guard settings.filterIntensity < 1 else { return output }
        let mix = CIFilter.dissolveTransition()
        mix.inputImage = input
        mix.targetImage = output
        mix.time = Float(settings.filterIntensity)
        return mix.outputImage?.cropped(to: input.extent) ?? output
    }

    /// Vignette (darkens the corners)
    static func vignetted(_ input: CIImage, _ settings: EditSettings) -> CIImage {
        guard settings.vignette > 0 else { return input }
        let filter = CIFilter.vignette()
        filter.inputImage = input
        filter.intensity = Float(settings.vignette / 100 * 1.5)
        filter.radius = 1.5
        return filter.outputImage?.cropped(to: input.extent) ?? input
    }

    /// Moves the image so its origin is at (0, 0) at the bottom left
    static func normalized(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// Applies the edits to the full-size image and saves it (the original file isn't changed)
    /// - Parameter previewMask: The people and objects found in the preview. Used if none are found in the full-size image,
    ///   so the copy isn't saved with the background unchanged when the preview showed it changed
    static func export(from url: URL, settings: EditSettings, to destination: URL, format: ExportFormat,
                       previewMask: CGImage? = nil) -> Bool {
        guard let source = ViewerModel.deepColorImage(at: url)
                ?? CanvasView.decodeImage(at: url)?.processingImage else { return false }
        // When changing the background, find the people and objects again in the full-size image (sharper edges)
        let mask = settings.background == .none ? nil : (SubjectMask.make(for: source) ?? previewMask)
        // Analyze Auto Enhance once on the full-size image (some filter values depend on the pixel count)
        guard let edited = render(source, settings, mask: mask) else { return false }
        return ViewerModel.writeImage(edited, metadataFrom: url, to: destination, format: format)
    }

    /// The smallest crop width and height (relative to the image size)
    static let minimumCropSize: CGFloat = 0.05

    /// The crop rectangle after dragging a handle of the frame (the opposite edges and corners don't move)
    /// - Parameters:
    ///   - start: The rectangle when the drag began (relative)
    ///   - left, right, top, bottom: The edges the handle moves
    ///   - dx, dy: How far it was dragged (relative to the image size)
    ///   - ratio: The aspect ratio (width ÷ height in pixels). nil if free
    ///   - imageAspect: The image's width ÷ height
    ///   - minimum: The smallest width and height (relative)
    static func resizedCrop(_ start: CGRect, left: Bool, right: Bool, top: Bool, bottom: Bool,
                            dx: CGFloat, dy: CGFloat, ratio: CGFloat?, imageAspect: CGFloat,
                            minimum: CGFloat) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if left { minX = min(max(start.minX + dx, 0), maxX - minimum) }
        if right { maxX = max(min(start.maxX + dx, 1), minX + minimum) }
        if top { minY = min(max(start.minY + dy, 0), maxY - minimum) }
        if bottom { maxY = max(min(start.maxY + dy, 1), minY + minimum) }

        guard let ratio, imageAspect > 0 else {
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        // Keep the aspect ratio (relative width ÷ height). Size it by whichever of the horizontal and vertical movement
        // changes it more (so dragging a corner straight up or down also resizes), and shrink if it overflows
        let normalizedRatio = ratio / imageAspect
        let widthFromX = maxX - minX
        let widthFromY = (maxY - minY) * normalizedRatio
        let followsY = abs(widthFromY - start.height * normalizedRatio) > abs(widthFromX - start.width)
        // Keep both the width and the height at least the minimum (each edge alone was checked above)
        var width = max(followsY ? widthFromY : widthFromX, minimum, minimum * normalizedRatio)
        var height = width / normalizedRatio
        let anchorX = left ? start.maxX : start.minX
        let anchorY = top ? start.maxY : start.minY
        let maxWidth = left ? anchorX : 1 - anchorX
        let maxHeight = top ? anchorY : 1 - anchorY
        if height > maxHeight {
            height = maxHeight
            width = height * normalizedRatio
        }
        if width > maxWidth {
            width = maxWidth
            height = width / normalizedRatio
        }
        let x = left ? anchorX - width : anchorX
        let y = top ? anchorY - height : anchorY
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The crop rectangle for a chosen aspect ratio: the largest that fits the image, keeping the current center
    /// - Parameters:
    ///   - ratio: The crop's width ÷ height (in pixels)
    ///   - imageAspect: The image's width ÷ height
    static func cropRect(ratio: CGFloat, imageAspect: CGFloat, around current: CGRect) -> CGRect {
        // Width ÷ height in relative terms
        let normalizedRatio = ratio / imageAspect
        var width: CGFloat = 1
        var height = width / normalizedRatio
        if height > 1 {
            height = 1
            width = normalizedRatio
        }
        var x = current.midX - width / 2
        var y = current.midY - height / 2
        x = min(max(x, 0), 1 - width)
        y = min(max(y, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Finds the people and objects in the photo (with macOS's Vision, on the Mac)
enum SubjectMask {
    /// A gray image the same size as the image, white for the people and objects and black for the background. nil if none are found
    static func make(for image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let buffer = try? observation.generateScaledMaskForImage(forInstances: observation.allInstances,
                                                                       from: handler) else { return nil }
        let mask = CIImage(cvPixelBuffer: buffer)
        return EditRenderer.context.createCGImage(mask, from: mask.extent, format: .L8,
                                                  colorSpace: CGColorSpaceCreateDeviceGray())
    }
}

/// A container to pass an image across threads (not changed after it's made)
struct SendableImage: @unchecked Sendable {
    let cgImage: CGImage
}

// MARK: - Auto Enhance analysis result

/// Which filters Auto Enhance applies, with which values.
/// Analyzing the photo (brightness distribution, skin tones and so on) is slow, so it's done once, not on every slider change.
/// The values inside (numbers, vectors, colors) aren't changed after it's made, so it can be passed across threads (@unchecked Sendable)
struct AutoEnhancement: @unchecked Sendable {
    /// The name of a filter and its values other than the input image
    private let steps: [(name: String, parameters: [String: Any])]

    /// The filter names (in the order applied)
    var filterNames: [String] { steps.map(\.name) }

    /// Analyzes the image and decides the Auto Enhance adjustments (no red-eye correction)
    static func analyze(_ image: CIImage) -> AutoEnhancement {
        let filters = image.autoAdjustmentFilters(options: [.redEye: false])
        return AutoEnhancement(steps: filters.map { filter in
            var parameters: [String: Any] = [:]
            for key in filter.inputKeys where key != kCIInputImageKey {
                if let value = filter.value(forKey: key) { parameters[key] = value }
            }
            return (filter.name, parameters)
        })
    }

    /// Applies the analyzed adjustments
    func apply(to input: CIImage) -> CIImage {
        var image = input
        for step in steps {
            guard let filter = CIFilter(name: step.name) else { continue }
            for (key, value) in step.parameters { filter.setValue(value, forKey: key) }
            filter.setValue(image, forKey: kCIInputImageKey)
            image = filter.outputImage ?? image
        }
        return image.cropped(to: input.extent)
    }
}
