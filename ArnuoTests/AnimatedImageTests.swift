import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Recognizing APNG and animated WebP as images whose frames ImageIO steps through
@Suite("Animated images")
struct AnimatedImageTests {
    @Test("An APNG with two or more frames is read as an animated image")
    func apngIsAnimated() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CanvasView.hasAnimationFrames(source))
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.isAnimated)
        // The display size is the same as the first frame
        #expect(decoded.size == CGSize(width: 40, height: 20))
    }

    @Test("The number of frames and how many times the file plays are read (0 repeats forever)")
    func readsFrameCountAndLoops() throws {
        let folder = try TemporaryFolder()
        let looping = try #require(CanvasView.decodeImage(at: try folder.writeAPNG("loop.png")))
        #expect(looping.frameCount == 2)
        #expect(looping.loopCount == nil)
        let once = try #require(CanvasView.decodeImage(at: try folder.writeAPNG("once.png", loopCount: 1)))
        #expect(once.frameCount == 2)
        #expect(once.loopCount == 1)
    }

    @Test("Animation frames are turned to the EXIF orientation, and frames already upright are used as they are")
    @MainActor
    func framesFollowOrientation() throws {
        let frame = try TestImage.make(width: 40, height: 20)
        #expect(CanvasView.displayFrame(frame, orientation: 1) === frame)
        let turned = CanvasView.displayFrame(frame, orientation: 6)   // 90° clockwise
        #expect(turned.width == 20 && turned.height == 40)
        let mirrored = CanvasView.displayFrame(frame, orientation: 2)   // Flipped horizontally
        #expect(mirrored.width == 40 && mirrored.height == 20)
        #expect(mirrored !== frame)
    }

    @Test("Animation frames too large for the GPU are scaled down to 16384 pixels")
    @MainActor
    func largeFramesAreScaledDown() throws {
        let frame = try TestImage.make(width: 16400, height: 10)
        let scaled = CanvasView.displayFrame(frame, orientation: 1)
        #expect(scaled.width == 16384)
    }

    @Test("An animated GIF without a .gif extension is read like other GIFs (NSImage steps through its frames)")
    func gifWithOtherExtensionUsesNSImage() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("anim.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        for _ in 0..<2 { CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20), nil) }
        #expect(CGImageDestinationFinalize(destination))

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(!decoded.isAnimated)   // Not ImageIO's frame animation
        let rep = try #require(decoded.image.representations.first as? NSBitmapImageRep)
        #expect(rep.value(forProperty: .frameCount) as? Int == 2)
    }

    @Test("A single-frame PNG isn't animated")
    func stillPNGIsNotAnimated() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("still.png")
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(!decoded.isAnimated)
    }

    @Test("ICO and TIFF aren't animated even with several images inside")
    func multiImageFormatsAreNotAnimated() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("pages.tiff")
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, try TestImage.make(width: 10, height: 10), nil)
        CGImageDestinationAddImage(destination, try TestImage.make(width: 10, height: 10), nil)
        #expect(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(!CanvasView.hasAnimationFrames(source))
    }

    @Test("ImageIO delivers the APNG frames in order")
    @MainActor
    func imageIODeliversFrames() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let counter = FrameCounter()
        let status = CGAnimateImageAtURLWithBlock(url as CFURL, nil) { _, _, stop in
            counter.count += 1
            if counter.count >= 2 { stop.pointee = true }
        }
        #expect(status == noErr)
        for _ in 0..<40 where counter.count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(counter.count >= 2)
    }
}

/// Counts the frames received (frames arrive on the main queue)
private final class FrameCounter {
    var count = 0
}
