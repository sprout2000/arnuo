import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Editing (crop, rotation, flip, adjustments, filters)
@Suite("Edit")
struct EditTests {
    /// An image red on the left half and blue on the right half
    private func twoColorImage(width: Int = 40, height: Int = 20) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try #require(context.makeImage())
    }

    /// The color at a position with the origin at the top left (0 to 255)
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> (red: Int, green: Int, blue: Int) {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        let offset = (y * width + x) * 4
        return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
    }

    private func isRed(_ color: (red: Int, green: Int, blue: Int)) -> Bool {
        color.red > 180 && color.blue < 80
    }

    private func isBlue(_ color: (red: Int, green: Int, blue: Int)) -> Bool {
        color.blue > 180 && color.red < 80
    }

    // MARK: - Rotation, flip and crop

    @Test("With no changes, the size is the same as the original")
    func noChangeKeepsSize() throws {
        let image = try twoColorImage()
        let result = try #require(EditRenderer.render(image, EditSettings()))
        #expect(result.width == 40 && result.height == 20)
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        #expect(isBlue(try pixel(result, x: 35, y: 10)))
    }

    @Test("Rotating right swaps width and height, and what was on the left comes to the top")
    func rotateRight() throws {
        var settings = EditSettings()
        settings.quarterTurns = 1
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 40)
        #expect(isRed(try pixel(result, x: 10, y: 5)))
        #expect(isBlue(try pixel(result, x: 10, y: 35)))
    }

    @Test("Flipping horizontally swaps the left and right colors")
    func flipHorizontal() throws {
        var settings = EditSettings()
        settings.flipHorizontal = true
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isBlue(try pixel(result, x: 5, y: 10)))
        #expect(isRed(try pixel(result, x: 35, y: 10)))
    }

    @Test("Cropping gives the size of the crop")
    func cropLeftHalf() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 20)
        #expect(isRed(try pixel(result, x: 10, y: 10)))
    }

    @Test("The Crop & Rotate tab shows the uncropped image")
    func previewWithoutCrop() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, applyCrop: false))
        #expect(result.width == 40 && result.height == 20)
    }

    @Test("Straightening doesn't change the size (it enlarges so no empty corners show)")
    func straightenKeepsSize() throws {
        var settings = EditSettings()
        settings.straighten = 10
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
        // The corners aren't transparent either
        let corner = try pixel(result, x: 0, y: 0)
        #expect(corner.red + corner.green + corner.blue > 100)
    }

    // MARK: - Adjustments and filters

    @Test("Adjusting doesn't change the size")
    func adjustmentsKeepSize() throws {
        var settings = EditSettings()
        settings.exposure = 30
        settings.contrast = 20
        settings.highlights = 50
        settings.shadows = -40
        settings.saturation = -50
        settings.warmth = 40
        settings.vignette = 60
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
    }

    @Test("Minimum saturation makes it black and white")
    func desaturate() throws {
        var settings = EditSettings()
        settings.saturation = -100
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        let color = try pixel(result, x: 5, y: 10)
        #expect(abs(color.red - color.green) < 12 && abs(color.green - color.blue) < 12)
    }

    @Test("Raising sharpness sharpens the edge and lowering it softens it (0 leaves it unchanged)")
    func sharpness() throws {
        // Dark gray on the left half, light gray on the right. Sharpness is relative to the image size, so use a larger image
        let context = try #require(CGContext(
            data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.3, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        context.setFillColor(red: 0.7, green: 0.7, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        let image = try #require(context.makeImage())

        // The brightness just left of the edge (the dark side)
        func edge(_ sharpness: Double) throws -> Int {
            var settings = EditSettings()
            settings.sharpness = sharpness
            let result = try #require(EditRenderer.render(image, settings))
            #expect(result.width == 400 && result.height == 200)
            return try pixel(result, x: 199, y: 100).red
        }
        let plain = try edge(0)
        #expect(try edge(100) < plain)    // The dark side gets darker
        #expect(try edge(-100) > plain)   // Blurred, it mixes with the light side
    }

    @Test("The Mono filter makes it black and white, and intensity 0 leaves it unchanged")
    func monoFilter() throws {
        var settings = EditSettings()
        settings.filter = .mono
        let mono = try #require(EditRenderer.render(try twoColorImage(), settings))
        let gray = try pixel(mono, x: 5, y: 10)
        #expect(abs(gray.red - gray.green) < 12 && abs(gray.green - gray.blue) < 12)

        settings.filterIntensity = 0
        let original = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isRed(try pixel(original, x: 5, y: 10)))
    }

    @Test("No filter changes the size", arguments: EditFilter.allCases)
    func everyFilterKeepsSize(filter: EditFilter) throws {
        var settings = EditSettings()
        settings.filter = filter
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 40 && result.height == 20)
    }

    // MARK: - Aspect ratios

    @Test("Choosing an aspect ratio makes the largest crop that fits the image")
    func cropRectForAspect() {
        // A landscape (2:1) image to a square
        let square = EditRenderer.cropRect(ratio: 1, imageAspect: 2, around: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(abs(square.width - 0.5) < 0.0001 && abs(square.height - 1) < 0.0001)
        #expect(abs(square.minX - 0.25) < 0.0001)
        // Even a crop near an edge doesn't extend outside the image
        let edge = EditRenderer.cropRect(ratio: 1, imageAspect: 2, around: CGRect(x: 0.9, y: 0, width: 0.1, height: 1))
        #expect(edge.maxX <= 1.0001)
    }

    @Test("The Original ratio is the image's own, portrait for portrait images")
    func originalAspectRatio() {
        #expect(CropAspect.original.ratio(original: 2) == 2)
        #expect(CropAspect.original.ratio(original: 0.5) == 0.5)
        #expect(CropAspect.free.ratio(original: 2) == nil)
    }

    // MARK: - Markup

    @Test("A pen stroke is drawn into the image")
    func penStrokeIsDrawn() throws {
        var settings = EditSettings()
        // Draw a red vertical line over the right half (blue)
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(isRed(try pixel(result, x: 30, y: 10)))
        #expect(isBlue(try pixel(result, x: 37, y: 10)))
    }

    @Test("Markup colors are sRGB, also on images in another color space (e.g. Display P3 photos)")
    func strokeColorIsSRGBOnDisplayP3() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let image = try #require(context.makeImage())
        // A green that differs between sRGB and Display P3 when the same numbers are used
        let color = RGBColor(red: 0.2, green: 0.6, blue: 0.3)
        let stroke = MarkupStroke(tool: .pen, color: color, width: 0.3,
                                  points: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.8, y: 0.5)])
        let result = try #require(EditRenderer.drawStrokes([stroke], on: image, crop: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                           geometrySize: CGSize(width: 40, height: 40)))
        let drawn = try pixel(result, x: 20, y: 20)
        #expect(abs(drawn.red - 51) <= 4)
        #expect(abs(drawn.green - 153) <= 4)
        #expect(abs(drawn.blue - 77) <= 4)
    }

    @Test("When no people or objects were found in the preview, the background is saved unchanged")
    func backgroundUnchangedWhenSubjectNotFound() {
        var settings = EditSettings()
        settings.background = .blur
        #expect(EditSession.settingsForSaving(settings, subjectNotFound: true).background == BackgroundMode.none)
        #expect(EditSession.settingsForSaving(settings, subjectNotFound: false).background == .blur)
        // The other edits are kept
        settings.quarterTurns = 1
        #expect(EditSession.settingsForSaving(settings, subjectNotFound: true).quarterTurns == 1)
    }

    @Test("The stroke is drawn over the same place in the cropped image")
    func strokeFollowsCrop() throws {
        var settings = EditSettings()
        settings.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)   // Only the right half (blue)
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings))
        #expect(result.width == 20 && result.height == 20)
        #expect(isRed(try pixel(result, x: 10, y: 10)))   // The center of the cropped image
        #expect(isBlue(try pixel(result, x: 2, y: 10)))
    }

    @Test("Strokes aren't drawn into the image for display (they're drawn on screen)")
    func previewOmitsMarkup() throws {
        var settings = EditSettings()
        settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.1,
                                         points: [CGPoint(x: 0.75, y: 0.1), CGPoint(x: 0.75, y: 0.9)])]
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, drawsMarkup: false))
        #expect(isBlue(try pixel(result, x: 30, y: 10)))
    }

    @Test("Rotating a position right moves the top left to the top right, and the top right to the bottom right")
    func rotatedPoint() {
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0, y: 0), clockwiseTurns: 1) == CGPoint(x: 1, y: 0))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 1, y: 0), clockwiseTurns: 1) == CGPoint(x: 1, y: 1))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0, y: 0), clockwiseTurns: -1) == CGPoint(x: 0, y: 1))
        #expect(EditRenderer.rotatedPoint(CGPoint(x: 0.2, y: 0.3), clockwiseTurns: 4) == CGPoint(x: 0.2, y: 0.3))
    }

    @Test("Rotating or flipping the image moves the markup strokes with it")
    @MainActor
    func strokesFollowRotationAndFlip() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        let session = EditSession(url: url, quarterTurns: 0)
        session.settings.strokes = [MarkupStroke(tool: .pen, color: .red, width: 0.01, points: [CGPoint(x: 0, y: 0)])]
        session.rotate(by: 1)
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 1, y: 0)])
        session.flipHorizontally()
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 0, y: 0)])
        session.flipVertically()
        #expect(session.settings.strokes.first?.points == [CGPoint(x: 0, y: 1)])
    }

    /// Where the single red pixel is in the image (from the top left)
    private func redPixel(in image: CIImage) throws -> (x: Int, y: Int, width: Int, height: Int) {
        let cg = try #require(CIContext().createCGImage(image, from: image.extent))
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let i = try #require(stride(from: 0, to: pixels.count, by: 4).first { pixels[$0] > 128 && pixels[$0 + 2] < 128 }) / 4
        return (i % width, i / width, width, height)
    }

    /// A 3 × 2 black image with only the top left pixel red
    private func cornerImage() throws -> CIImage {
        let context = try #require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 3, height: 2))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 1, width: 1, height: 1))   // The origin is at the bottom left, so y = 1 is the top row
        return CIImage(cgImage: try #require(context.makeImage()))
    }

    @Test("Rotating a flipped image turns the shown image in the chosen direction", arguments: [
        (true, false), (false, true), (true, true)
    ])
    @MainActor
    func rotatingFlippedImage(flipHorizontal: Bool, flipVertical: Bool) throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        let image = try cornerImage()
        if flipHorizontal { session.flipHorizontally() }
        if flipVertical { session.flipVertically() }
        let flipped = try redPixel(in: EditRenderer.geometry(image, session.settings))

        session.rotate(by: 1)
        let rotated = try redPixel(in: EditRenderer.geometry(image, session.settings))
        // Turning clockwise moves the pixel at (x, y) to (height - 1 - y, x)
        #expect(rotated.width == flipped.height && rotated.height == flipped.width)
        #expect(rotated.x == flipped.height - 1 - flipped.y)
        #expect(rotated.y == flipped.x)
    }

    @Test("Flipping a straightened image turns its angle the other way")
    @MainActor
    func flippingMirrorsStraighten() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.straighten = 5
        session.flipHorizontally()
        #expect(session.settings.straighten == -5)
        session.flipVertically()
        #expect(session.settings.straighten == 5)
        // An angle of 0 stays 0 (not -0, which would show as "-0.0°")
        session.settings.straighten = 0
        session.flipHorizontally()
        #expect(session.settings.straighten.sign == .plus)
    }

    @Test("Undo removes the last stroke, and Clear All removes them all")
    @MainActor
    func undoAndClearMarkup() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.drawMarkup(at: CGPoint(x: 0.1, y: 0.1))
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.endMarkup()
        session.drawMarkup(at: CGPoint(x: 0.8, y: 0.8))
        session.endMarkup()
        #expect(session.settings.strokes.count == 2)
        #expect(session.settings.strokes.first?.points.count == 2)
        session.undoStroke()
        #expect(session.settings.strokes.count == 1)
        session.clearMarkup()
        #expect(session.settings.strokes.isEmpty)
    }

    @Test("The eraser removes only the strokes it passes over")
    @MainActor
    func eraserRemovesTouchedStroke() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [
            MarkupStroke(tool: .pen, color: .red, width: 0.01, points: [CGPoint(x: 0.1, y: 0.1)]),
            MarkupStroke(tool: .pen, color: RGBColor(preset: .blue), width: 0.01, points: [CGPoint(x: 0.9, y: 0.9)])
        ]
        session.markupTool = .eraser
        session.drawMarkup(at: CGPoint(x: 0.1, y: 0.1))
        session.endMarkup()
        #expect(session.settings.strokes.map(\.color) == [RGBColor(preset: .blue)])
    }

    @Test("The eraser touches the lines between a stroke's points, and erases along its own path")
    @MainActor
    func eraserFollowsLines() throws {
        // A quick stroke with only two points far apart
        let line = MarkupStroke(tool: .pen, color: .red, width: 0.01,
                                points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)])
        let scale = CGSize(width: 1, height: 1)
        let radius = EditSession.eraserRadius
        let middle = CGPoint(x: 0.5, y: 0.5)
        #expect(EditSession.eraser(from: middle, to: middle, touches: line, radius: radius, scale: scale))
        // Sweeping across the line between two samples on either side of it
        #expect(EditSession.eraser(from: CGPoint(x: 0.5, y: 0.3), to: CGPoint(x: 0.5, y: 0.7),
                                   touches: line, radius: radius, scale: scale))
        // Away from it
        let away = CGPoint(x: 0.5, y: 0.7)
        #expect(!EditSession.eraser(from: away, to: away, touches: line, radius: radius, scale: scale))

        // In the editor, the eraser dragged quickly across the stroke erases it
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [line]
        session.markupTool = .eraser
        session.drawMarkup(at: CGPoint(x: 0.5, y: 0.2))
        session.drawMarkup(at: CGPoint(x: 0.5, y: 0.8))
        session.endMarkup()
        #expect(session.settings.strokes.isEmpty)
    }

    @Test("Each preset color has its own name for VoiceOver")
    func presetColorNames() {
        let names = MarkupColor.allCases.map(\.name)
        let noneEmpty = names.allSatisfy { !$0.isEmpty }
        #expect(noneEmpty)
        #expect(Set(names).count == MarkupColor.allCases.count)
    }

    @Test("Markup can be drawn in any color, not only the presets")
    @MainActor
    func customMarkupColor() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        let custom = RGBColor(red: 0.27, green: 0.52, blue: 0.79)
        session.markupTool = .pen
        session.markupColor = custom
        session.drawMarkup(at: CGPoint(x: 0.5, y: 0.5))
        session.endMarkup()
        #expect(session.settings.strokes.map(\.color) == [custom])
    }

    // MARK: - Background

    /// A mask image white on the left half (the subject) and black on the right half (the background)
    private func leftHalfMask(width: Int = 40, height: Int = 20) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return try #require(context.makeImage())
    }

    @Test("Replacing the background keeps the subject and changes only the background to the chosen color")
    func replaceBackground() throws {
        var settings = EditSettings()
        settings.background = .color
        settings.backgroundColor = .white
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        let background = try pixel(result, x: 35, y: 10)
        #expect(background.red > 230 && background.green > 230 && background.blue > 230)
    }

    @Test("The background can be replaced with any color, not only the 9 presets")
    func replaceBackgroundWithCustomColor() throws {
        var settings = EditSettings()
        settings.background = .color
        settings.backgroundColor = RGBColor(red: 0x45 / 255.0, green: 0x85 / 255.0, blue: 0xCA / 255.0)
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        #expect(isRed(try pixel(result, x: 5, y: 10)))
        let background = try pixel(result, x: 35, y: 10)
        #expect(abs(Int(background.red) - 0x45) <= 6)
        #expect(abs(Int(background.green) - 0x85) <= 6)
        #expect(abs(Int(background.blue) - 0xCA) <= 6)
    }

    @Test("Custom colors are clamped to 0 to 1, and can be made from presets and SwiftUI colors")
    func rgbColor() throws {
        let clamped = RGBColor(red: -0.5, green: 0.5, blue: 2)
        #expect(clamped == RGBColor(red: 0, green: 0.5, blue: 1))
        #expect(RGBColor(preset: .white) == .white)
        let blue = MarkupColor.blue.components
        #expect(RGBColor(preset: .blue) == RGBColor(red: Double(blue.red), green: Double(blue.green), blue: Double(blue.blue)))
        let roundTrip = try #require(RGBColor(color: RGBColor(red: 0.27, green: 0.52, blue: 0.79).color))
        #expect(abs(roundTrip.red - 0.27) < 0.001)
        #expect(abs(roundTrip.green - 0.52) < 0.001)
        #expect(abs(roundTrip.blue - 0.79) < 0.001)
    }

    @Test("Without a mask, the background isn't changed")
    func backgroundWithoutMask() throws {
        var settings = EditSettings()
        settings.background = .color
        let result = try #require(EditRenderer.render(try twoColorImage(), settings, mask: nil))
        #expect(isBlue(try pixel(result, x: 35, y: 10)))
    }

    @Test("When saving as JPEG, transparent areas become white")
    func jpegFlattensTransparency() throws {
        var settings = EditSettings()
        settings.background = .remove
        let removed = try #require(EditRenderer.render(try twoColorImage(), settings, mask: try leftHalfMask()))
        let flattened = try #require(ViewerModel.flattenedOnWhite(removed))
        let background = try pixel(flattened, x: 35, y: 10)
        #expect(background.red > 230 && background.green > 230 && background.blue > 230)
        #expect(isRed(try pixel(flattened, x: 5, y: 10)))
    }

    @Test("An image without transparency is saved as JPEG as it is")
    func jpegKeepsOpaqueImage() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let opaque = try #require(context.makeImage())
        // Only images with transparency are composited; one without is returned unchanged
        let flattened = try #require(ViewerModel.flattenedOnWhite(opaque))
        #expect(flattened === opaque)
    }

    // MARK: - Saving

    @Test("Saves the edited image made from the full-size original (the original file isn't changed)")
    func exportEditedCopy() throws {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("a.png", width: 400, height: 200)
        let destination = folder.file("a-edited.jpg")
        var settings = EditSettings()
        settings.quarterTurns = 1
        settings.crop = CGRect(x: 0, y: 0, width: 1, height: 0.5)
        #expect(EditRenderer.export(from: source, settings: settings, to: destination, format: .jpeg))

        let output = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 200)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 200)
        // The original file is unchanged
        let original = try #require(CGImageSourceCreateWithURL(source as CFURL, nil))
        let originalProps = try #require(CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any])
        #expect(originalProps[kCGImagePropertyPixelWidth] as? Int == 400)
    }

    @Test("The name for saving edits gets -edited")
    func editedFileName() {
        let url = URL(fileURLWithPath: "/tmp/photo.png")
        #expect(ViewerModel.exportFileName(for: url, format: .jpeg, size: nil, suffix: "-edited") == "photo-edited.jpg")
    }
}
