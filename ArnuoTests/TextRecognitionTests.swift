import AppKit
import CoreGraphics
import Testing
@testable import Arnuo

/// The reading order of recognized text and the languages used for recognition
@Suite("Text recognition")
struct TextRecognitionTests {
    @Test("Lines are read from the top, left to right, even when slightly tilted or of mixed sizes")
    func readingOrder() {
        // Vision's origin is at the bottom left
        let boxes = [
            CGRect(x: 0.5, y: 0.80, width: 0.4, height: 0.10),   // Top line, right (a little higher)
            CGRect(x: 0.1, y: 0.50, width: 0.3, height: 0.05),   // Second line, left
            CGRect(x: 0.0, y: 0.78, width: 0.4, height: 0.10),   // Top line, left (a little lower)
            CGRect(x: 0.6, y: 0.51, width: 0.3, height: 0.05),   // Second line, right
            CGRect(x: 0.3, y: 0.775, width: 0.1, height: 0.02)   // A small word on the top line, in the middle
        ]
        #expect(TextRecognizer.readingOrder(boxes) == [2, 4, 0, 1, 3])
    }

    @Test("Traditional Chinese is matched to Traditional Chinese, not to the first Chinese")
    func recognitionLanguage() {
        let supported = ["en-US", "ja-JP", "zh-Hans", "zh-Hant", "ko-KR"]
        #expect(TextRecognizer.recognitionLanguage(for: "zh-Hant-TW", supported: supported) == "zh-Hant")
        #expect(TextRecognizer.recognitionLanguage(for: "zh-Hans-CN", supported: supported) == "zh-Hans")
        #expect(TextRecognizer.recognitionLanguage(for: "zh-HK", supported: supported) == "zh-Hant")
        #expect(TextRecognizer.recognitionLanguage(for: "en-GB", supported: supported) == "en-US")
        #expect(TextRecognizer.recognitionLanguage(for: "ja-JP", supported: supported) == "ja-JP")
        #expect(TextRecognizer.recognitionLanguage(for: "fi-FI", supported: supported) == nil)
    }
    /// Writes a PNG with the text drawn in the color over a transparent background
    private func writeTransparentText(_ text: String, color: NSColor, in folder: TemporaryFolder) throws -> URL {
        let context = try #require(CGContext(data: nil, width: 600, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: NSPoint(x: 20, y: 50),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: color])
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(context.makeImage())
        let url = folder.file("text.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test("Dark text on a transparent background is read (transparent areas aren't taken as black)")
    func darkTextOnTransparency() throws {
        let folder = try TemporaryFolder()
        let url = try writeTransparentText("Hello World", color: .black, in: folder)
        #expect(ViewerModel.recognizeText(in: url, quarterTurns: 0).joined(separator: " ").contains("Hello"))
    }

    @Test("Light text on a transparent background is read too")
    func lightTextOnTransparency() throws {
        let folder = try TemporaryFolder()
        let url = try writeTransparentText("Hello World", color: .white, in: folder)
        #expect(ViewerModel.recognizeText(in: url, quarterTurns: 0).joined(separator: " ").contains("Hello"))
    }

    /// A 20×10 image in a bitmap with an alpha channel, filled opaque except for the given number of clear pixels
    private func imageWithAlpha(clearPixels: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        if clearPixels > 0 { context.clear(CGRect(x: 19, y: 9, width: clearPixels, height: 1)) }
        return try #require(context.makeImage())
    }

    @Test("An opaque image with an alpha channel (as after scaling or rotating) isn't taken as transparent")
    func opaqueImageWithAlphaChannel() throws {
        let opaque = try imageWithAlpha(clearPixels: 0)
        #expect(opaque.hasAlpha)
        #expect(!opaque.hasTransparentPixels)
        // A single clear pixel, in the last row and column, is found
        #expect(try imageWithAlpha(clearPixels: 1).hasTransparentPixels)
        // Without an alpha channel, nothing is transparent
        #expect(try #require(opaque.flattened(onGray: 1)).hasTransparentPixels == false)
    }
}
