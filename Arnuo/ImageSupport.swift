import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Finds an image's actual size (pixels).
/// Kept here so the information display, saving, resizing and swipe prefetching all get the same value
enum ImageSize {
    /// The width and height as displayed (pixels, with the EXIF orientation applied).
    /// For ICO and ICNS, the largest image inside (the same one used for display).
    /// Formats ImageIO can't read (such as SVG) are read with NSImage
    nonisolated static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        pixelSize(of: url, source: CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    /// Uses an already opened ImageIO source (so the same file isn't opened again and again).
    /// If source is nil, the format can't be read by ImageIO, so it's read with NSImage
    nonisolated static func pixelSize(of url: URL, source: CGImageSource?) -> (width: Int, height: Int)? {
        if let source, let size = propertiesSize(of: source, url: url) { return size }
        guard let image = NSImage(contentsOf: url) else { return nil }
        return representationsSize(of: image)
    }

    /// From the file's header only (fast, since the image itself isn't decoded). nil for formats ImageIO can't read
    nonisolated static func propertiesSize(of url: URL) -> (width: Int, height: Int)? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { propertiesSize(of: $0, url: url) }
    }

    /// From the header of an already opened ImageIO source
    nonisolated static func propertiesSize(of source: CGImageSource, url: URL) -> (width: Int, height: Int)? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        return orientedSize(of: source, at: Thumbnailer.largestImageIndex(of: source))
    }

    /// The size of the image at index in the source's header, as displayed (with its EXIF orientation)
    nonisolated static func orientedSize(of source: CGImageSource, at index: Int) -> (width: Int, height: Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return oriented(width: w, height: h, orientation: props[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// The width and height as displayed. If the EXIF orientation (1 to 8) is a 90° rotation (5 to 8), swap them
    nonisolated static func oriented(width: Int, height: Int, orientation: Int) -> (width: Int, height: Int) {
        (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// The actual size of an NSImage: the largest pixel size among its representations.
    /// For those without pixels (vector images such as SVG), the size in points
    nonisolated static func representationsSize(of image: NSImage) -> (width: Int, height: Int)? {
        var w = 0, h = 0
        for rep in image.representations {
            w = max(w, rep.pixelsWide)
            h = max(h, rep.pixelsHigh)
        }
        if w > 0, h > 0 { return (w, h) }
        return image.size.integerPixelSize
    }
}

/// Image formats grouped by extension
enum ImageFormat {
    /// Formats read with NSImage instead of ImageIO.
    /// SVG can't be handled by ImageIO, and for ICO and ICNS NSImage picks the right one of the sizes inside
    nonisolated static let decodedWithNSImage: Set<String> = ["svg", "ico", "icns"]

    /// Whether the file is read with NSImage: its extension is one of decodedWithNSImage and its contents agree.
    /// A file whose contents ImageIO knows as another format (a PNG named .svg, an animated GIF named .ico) is read
    /// with ImageIO like that format: NSImage goes by the extension and can't read it (or wouldn't play it)
    /// Each extension needs its own contents: NSImage reads a .svg file only as SVG (an icon named .svg fails too)
    nonisolated static func isReadWithNSImage(_ url: URL, source: CGImageSource?) -> Bool {
        let type = source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
        switch url.pathExtension.lowercased() {
        // ImageIO doesn't know SVG
        case "svg": return type == nil
        case "ico", "icns": return type.map(isMultiSizeIcon) ?? true
        default: return false
        }
    }

    /// Whether the contents are an icon with images of several sizes in one file (ICO, ICNS), whatever its name
    nonisolated static func isMultiSizeIcon(_ type: UTType) -> Bool {
        type.conforms(to: .ico) || type.conforms(to: .icns)
    }
}

extension CanvasView.DecodedImage {
    /// The CGImage used for processing (saving, copying, editing and so on).
    /// Images read with ImageIO are used as is; those read with NSImage (SVG, ICO, ICNS) are drawn at their actual size
    /// (for ICO and ICNS, the size of the largest image inside)
    var processingImage: CGImage? {
        if let cgImage { return cgImage }
        let fitted = ViewerModel.fittedSize(width: size.width, height: size.height, maxPixel: .infinity)
        return image.bitmap(width: fitted.width, height: fitted.height)
    }

    /// The CGImage used for processing, with its long side at most maxPixel.
    /// Bitmaps read with NSImage (ICO, ICNS) are taken at full size (an icon's largest image) and scaled down
    /// with high quality: asked for a smaller size, NSImage hands back a smaller image of an icon, and which one
    /// depends on the screen's scale. Vector images (SVG) are drawn at the smaller size directly (rather than
    /// drawing them in full first, which could need gigabytes)
    func processingImage(maxPixel: Int) -> CGImage? {
        if let cgImage { return ViewerModel.scaled(cgImage, maxPixel: maxPixel) }
        guard image.isVector else { return processingImage.flatMap { ViewerModel.scaled($0, maxPixel: maxPixel) } }
        let fitted = ViewerModel.fittedSize(width: size.width, height: size.height, maxPixel: Double(maxPixel))
        return image.drawnBitmap(width: fitted.width, height: fitted.height)
    }
}

extension NSImage {
    /// Whether it's a vector image (SVG, PDF), drawn at whatever size is asked. Checked by what it holds rather than
    /// "not a bitmap": an image made from a CGImage holds an NSCGImageSnapshotRep, which isn't an NSBitmapImageRep
    nonisolated var isVector: Bool {
        representations.contains { $0 is NSPDFImageRep || String(describing: type(of: $0)).contains("SVG") }
    }

    /// The image as a bitmap of this size. A vector image is drawn at exactly these pixels; for a bitmap, NSImage
    /// picks the image inside that best fits the size (and may hand back a larger one it already has, at no cost)
    nonisolated func bitmap(width: Int, height: Int) -> CGImage? {
        if isVector { return drawnBitmap(width: width, height: height) }
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// The image drawn into a bitmap of exactly this many pixels (in sRGB, with alpha). For vector images (SVG, PDF):
    /// NSImage's own cgImage(forProposedRect:) takes the rect as points and draws them at the screen's scale, twice
    /// as large on Retina
    nonisolated func drawnBitmap(width: Int, height: Int) -> CGImage? {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(in: CGRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        return context.makeImage()
    }
}

extension CGImage {
    /// The color space to draw with: the image's own (sRGB if it isn't RGB, or if it can't be drawn into,
    /// such as an input-only profile from a scanner or camera)
    var drawingColorSpace: CGColorSpace {
        if let colorSpace, colorSpace.model == .rgb, colorSpace.supportsOutput { return colorSpace }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Whether it has more than 8 bits per channel (16-bit PNG and TIFF and the like), which are kept when drawing
    var hasDeepColor: Bool { bitsPerComponent > 8 }

    /// A bitmap in the same color space as this image (to draw a new image into).
    /// 16 bits per channel for images with more than 8 (so they aren't reduced to 8 bits); 8 otherwise
    func makeBitmapContext(width: Int, height: Int,
                           alpha: CGImageAlphaInfo = .premultipliedLast) -> CGContext? {
        if hasDeepColor, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16,
                                                 bytesPerRow: 0, space: drawingColorSpace, bitmapInfo: alpha.rawValue) {
            return context
        }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: drawingColorSpace, bitmapInfo: alpha.rawValue)
    }

    /// Whether it has an alpha channel (it may have transparent areas)
    var hasAlpha: Bool {
        [.first, .last, .premultipliedFirst, .premultipliedLast].contains(alphaInfo)
    }

    /// Whether any pixel is less than fully opaque. An alpha channel alone doesn't say so: images redrawn to scale
    /// down or rotate, and images read with NSImage, get one even when they're opaque
    var hasTransparentPixels: Bool {
        guard hasAlpha else { return false }
        // Only the alpha channel, 8 bits per pixel. If it can't be read, take it as transparent (the safe side)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let data = context.data else { return true }
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytesPerRow = context.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        for y in 0..<height {
            let row = UnsafeBufferPointer<UInt8>(start: pixels + y * bytesPerRow, count: width)
            if row.contains(where: { $0 < 255 }) { return true }
        }
        return false
    }

    /// This image composited over an opaque gray (1 is white, 0 is black), without an alpha channel.
    /// Nil if compositing failed
    func flattened(onGray gray: CGFloat) -> CGImage? {
        guard let context = makeBitmapContext(width: width, height: height, alpha: .noneSkipLast) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(rect)
        context.draw(self, in: rect)
        return context.makeImage()
    }
}

/// A number of quarter turns clockwise as 0 to 3 (-1, a turn to the left, is 3)
nonisolated func normalizedTurns(_ turns: Int) -> Int {
    ((turns % 4) + 4) % 4
}
