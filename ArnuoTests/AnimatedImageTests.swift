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

    @Test("APNG frames shorter than 0.05 seconds keep their duration (ImageIO's DelayTime raises them to 0.05)",
          arguments: [0.016, 0.033, 0.04])
    func shortAPNGFramesKeepDuration(delay: Double) throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("fast.png", delay: delay)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let durations = AnimationFrameDecoder.frameDurations(source)
        #expect(durations.count == 2)
        #expect(durations.allSatisfy { abs($0 - delay) < 0.001 })
    }

    @Test("An APNG frame of 0.01 seconds or less is shown for 0.1 seconds, as for GIF and WebP")
    func zeroAPNGFrameIsTenthOfSecond() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("zero.png", delay: 0)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(AnimationFrameDecoder.frameDurations(source) == [0.1, 0.1])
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

    @Test("An animated GIF is read and played with ImageIO, repeating forever (also without a .gif extension, even one read with NSImage)",
          arguments: ["anim.gif", "anim.png", "anim.ico", "anim.icns"])
    func animatedGIFIsPlayedWithImageIO(name: String) throws {
        let folder = try TemporaryFolder()
        let url = try writeGIF(folder.file(name), loopCount: 1)

        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(decoded.isAnimated)
        #expect(decoded.frameCount == 2)
        #expect(decoded.loopCount == nil)   // Repeats forever, whatever the file says
        #expect(decoded.size == CGSize(width: 40, height: 20))
        // The first frame is read with ImageIO (decoded in the background, not drawn from an NSImage on the main thread)
        let first = try #require(decoded.cgImage)
        #expect(first.width == 40 && first.height == 20)
    }

    @Test("A large animated GIF's first frame is read scaled down, like a photo")
    func largeAnimatedGIFIsScaledDown() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("big.gif")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        for _ in 0..<2 {
            CGImageDestinationAddImage(destination, try TestImage.make(width: 3000, height: 1000), nil)
        }
        #expect(CGImageDestinationFinalize(destination))

        let decoded = try #require(CanvasView.decodeImage(at: url, maxPixel: 1500))
        #expect(decoded.isAnimated && decoded.frameCount == 2)
        let first = try #require(decoded.cgImage)
        #expect(first.width == 1500)
        #expect(decoded.isReduced && decoded.size == CGSize(width: 3000, height: 1000))
    }

    @Test("A single-frame GIF isn't animated")
    func stillGIFIsNotAnimated() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("still.gif", type: .gif)
        let decoded = try #require(CanvasView.decodeImage(at: url))
        #expect(!decoded.isAnimated)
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

    @Test("The decoder delivers frames in order, going round after the last, and only a few ahead of the one shown")
    @MainActor
    func decoderDeliversFramesAhead() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let decoder = AnimationFrameDecoder(url: url, frameCount: 2, orientation: 1, aheadCount: 2)
        defer { decoder.cancel() }
        let received = FrameCounter()
        decoder.start(at: 1) { received.indices.append($0.index) }
        // Nothing has been shown, so it stops after two frames
        try await Task.sleep(for: .milliseconds(300))
        #expect(received.indices == [1, 0])

        // Each frame shown lets one more be decoded
        decoder.frameShown()
        decoder.frameShown()
        for _ in 0..<50 where received.indices.count < 4 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(received.indices == [1, 0, 1, 0])

        // After cancelling, nothing more arrives
        decoder.cancel()
        decoder.frameShown()
        try await Task.sleep(for: .milliseconds(200))
        #expect(received.indices.count == 4)
    }

    @Test("A decoded frame is ImageIO's composited frame, as a bitmap in the GPU's layout")
    func decodedFrameMatchesImageIO() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let frame = try #require(AnimationFrameDecoder.decodeFrame(source, at: 1, orientation: 1))
        let original = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(frame.width == original.width && frame.height == original.height)
        #expect(frame.alphaInfo == .premultipliedFirst)
        #expect(frame.bitmapInfo.contains(.byteOrder32Little))
        #expect(rgba(frame) == rgba(original))

        // A frame that needs turning comes back turned
        let turned = try #require(AnimationFrameDecoder.decodeFrame(source, at: 0, orientation: 6))
        #expect(turned.width == original.height && turned.height == original.width)

        // Frames come in the screen's color space, turned or not, with the same colors
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let inP3 = try #require(AnimationFrameDecoder.decodeFrame(source, at: 1, orientation: 1, colorSpace: p3))
        #expect(inP3.colorSpace?.name == CGColorSpace.displayP3)
        #expect(zip(rgba(inP3), rgba(original)).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        let turnedP3 = try #require(AnimationFrameDecoder.decodeFrame(source, at: 0, orientation: 6, colorSpace: p3))
        #expect(turnedP3.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test("Frames read into memory (for a disk that can be ejected) are the same as frames read from the file")
    func sourceReadIntoMemoryMatchesFile() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        // A temporary folder is on the Mac's own disk: played from the file, as before
        #expect(!AnimationFrameDecoder.isOnEjectableVolume(url))
        let (mapped, none) = try #require(AnimationFrameDecoder.makeSource(url))
        #expect(none == nil)
        let (inMemory, read) = try #require(AnimationFrameDecoder.makeSource(url, readsIntoMemory: true))
        #expect(read != nil)
        #expect(CGImageSourceGetCount(inMemory) == CGImageSourceGetCount(mapped))
        for index in 0..<CGImageSourceGetCount(mapped) {
            let fromFile = try #require(AnimationFrameDecoder.decodeFrame(mapped, at: index, orientation: 1))
            let fromMemory = try #require(AnimationFrameDecoder.decodeFrame(inMemory, at: index, orientation: 1))
            #expect(rgba(fromMemory) == rgba(fromFile))
        }
        // Read into memory, it no longer needs the file: it's still read after the file is gone (as after an eject)
        try FileManager.default.removeItem(at: url)
        #expect(AnimationFrameDecoder.decodeFrame(inMemory, at: 1, orientation: 1) != nil)
    }

    @Test("Through a symbolic link, the file it points to is read into memory (its size, not the link's)")
    func linkIsReadAsItsTarget() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let link = folder.file("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let read = try #require(AnimationFrameDecoder.readIntoMemory(link.resolvingSymlinksInPath()))
        #expect(read.data.count == size)
        let (source, _) = try #require(AnimationFrameDecoder.makeSource(link, readsIntoMemory: true))
        #expect(CGImageSourceGetCount(source) > 1)
    }

    @Test("A file larger than the limit isn't read into memory (it's played from the file)")
    func largeFileIsNotReadIntoMemory() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("large.gif")
        // A sparse file: large, without writing that much
        #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(AnimationFrameDecoder.maxReadIntoMemory + 1))
        try handle.close()
        #expect(AnimationFrameDecoder.readIntoMemory(url) == nil)
    }

    @Test("Contents read before are used again while it's the same file, and read again once it changes")
    func keptReadIsReusedUntilFileChanges() throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let first = try #require(AnimationFrameDecoder.readIntoMemory(url))
        // Unchanged: the same contents are used (a stand-in shows they weren't read again)
        let standIn = AnimationFrameDecoder.KeptRead(file: first.file, data: Data([1, 2, 3]))
        let again = try #require(AnimationFrameDecoder.readIntoMemory(url, reusing: standIn))
        #expect(again.data == standIn.data)
        // Changed on disk: read again
        _ = try folder.writeAPNG("anim.png", width: 60, height: 30)
        let changed = try #require(AnimationFrameDecoder.readIntoMemory(url, reusing: first))
        #expect(changed.file != first.file)
        #expect(changed.data == (try Data(contentsOf: url)))
    }

    @Test("A file larger than one piece is read whole, and reading stops once playback is stopped")
    func readStopsWhenCancelled() throws {
        let folder = try TemporaryFolder()
        let url = folder.file("big.gif")
        let bytes = Data((0..<(AnimationFrameDecoder.readPieceSize * 2 + 123)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: url)
        let whole = try #require(AnimationFrameDecoder.readIntoMemory(url))
        #expect(whole.data == bytes)
        // Stopped after the first piece: nothing is returned, and no more is read
        var checks = 0
        #expect(AnimationFrameDecoder.readIntoMemory(url, isCancelled: { checks += 1; return checks > 1 }) == nil)
        #expect(checks == 2)
        // Stopped before reading: no source either (it isn't played from the file instead)
        #expect(AnimationFrameDecoder.makeSource(url, readsIntoMemory: true, isCancelled: { true }) == nil)
    }

    @MainActor
    @Test("A view keeps what its animation read into memory, and lets go of it when it shows another image")
    func viewKeepsReadUntilAnotherImage() async throws {
        let folder = try TemporaryFolder()
        let anim = try folder.writeAPNG("anim.png")
        let still = try folder.writeImage("still.png")
        let view = CanvasView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.source = .init(url: anim, modified: nil)
        for _ in 0..<250 where !view.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(view.hasImage)
        // As playing it from a disk that can be ejected would have kept it
        view.keptFrameRead = AnimationFrameDecoder.readIntoMemory(anim)
        #expect(view.keptFrameRead != nil)

        view.source = .init(url: still, modified: nil)
        for _ in 0..<250 where view.url != still || view.isLoadingImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(view.url == still)
        #expect(view.keptFrameRead == nil)
    }

    @MainActor
    @Test("A decoder hands back contents it read anew, and not ones it was given and used again")
    func decoderHandsBackNewReadsOnly() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeAPNG("anim.png")
        let count = try #require(CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount))
        // Read anew (as on a disk that can be ejected): handed back once
        let first = AnimationFrameDecoder(url: url, frameCount: count, orientation: 1, aheadCount: 1,
                                          readsIntoMemory: true)
        var handed: [AnimationFrameDecoder.KeptRead] = []
        first.start(at: 0, deliver: { _ in }, kept: { handed.append($0) })
        for _ in 0..<100 where handed.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        first.cancel()
        let kept = try #require(handed.first)
        #expect(handed.count == 1)

        // Given that read for the same unchanged file: used again, nothing handed back
        let second = AnimationFrameDecoder(url: url, frameCount: count, orientation: 1, aheadCount: 1,
                                           reusing: kept, readsIntoMemory: true)
        var frames = 0
        second.start(at: 0, deliver: { _ in frames += 1; second.frameShown() }, kept: { handed.append($0) })
        for _ in 0..<100 where frames < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        second.cancel()
        #expect(frames >= 2)
        #expect(handed.count == 1)
    }

    @Test("Frame durations: as the file says, with GIF frames of 0 or 0.01 seconds shown for 0.1 seconds")
    func frameDurations() throws {
        let folder = try TemporaryFolder()
        let gif = try #require(CGImageSourceCreateWithURL(try writeGIF(folder.file("a.gif")) as CFURL, nil))
        #expect(AnimationFrameDecoder.frameDurations(gif).map { ($0 * 1000).rounded() } == [50, 50])
        let fast = try #require(CGImageSourceCreateWithURL(try writeGIF(folder.file("fast.gif"), delay: 0.01) as CFURL, nil))
        #expect(AnimationFrameDecoder.frameDurations(fast).map { ($0 * 1000).rounded() } == [100, 100])
        let apng = try #require(CGImageSourceCreateWithURL(try folder.writeAPNG("anim.png") as CFURL, nil))
        #expect(AnimationFrameDecoder.frameDurations(apng).count == 2)
        #expect(AnimationFrameDecoder.frameDurations(apng).allSatisfy { $0 > 0 })
    }

    @Test("Plays are counted at the last frame, and also when the last frame was skipped because it couldn't be read")
    func playCounting() {
        // Plays twice through 3 frames: it ends on the last frame of the second play
        var progress = CanvasView.FrameProgress(loopsLeft: 2)
        for index in [0, 1, 2, 0, 1] {
            let shown = progress.advance(to: index, frameCount: 3)
            #expect(shown)
        }
        #expect(!progress.finished)
        let shownLast = progress.advance(to: 2, frameCount: 3)
        #expect(shownLast)
        #expect(progress.finished)

        // The last frame can't be read: frame 0 of the next play counts the play that ended on frame 1
        var skipping = CanvasView.FrameProgress(loopsLeft: 2)
        for index in [0, 1, 0, 1] {
            let shown = skipping.advance(to: index, frameCount: 3)
            #expect(shown)
        }
        #expect(skipping.loopsLeft == 1)
        let shownAfterEnd = skipping.advance(to: 0, frameCount: 3)
        #expect(!shownAfterEnd)   // Not shown: it stays on frame 1
        #expect(skipping.finished)

        // Repeating forever never finishes, skipped frames or not
        var forever = CanvasView.FrameProgress()
        for index in [0, 1, 2, 0, 1, 0, 1] {
            let shown = forever.advance(to: index, frameCount: 3)
            #expect(shown)
        }
        #expect(!forever.finished)

        // Continuing after a pause starts at the frame it expects: no play is counted
        var resumed = CanvasView.FrameProgress(nextIndex: 2, loopsLeft: 1)
        let shownResumed = resumed.advance(to: 2, frameCount: 3)
        #expect(shownResumed)
        #expect(resumed.finished)
    }

    @Test("Frames decoded ahead: as many as fit in the memory budget, between 1 and 3")
    func aheadCount() {
        #expect(AnimationFrameDecoder.aheadCount(width: 500, height: 500) == 3)
        #expect(AnimationFrameDecoder.aheadCount(width: 4000, height: 3000) == 2)   // 48 MB a frame
        #expect(AnimationFrameDecoder.aheadCount(width: 10000, height: 7500) == 1)
        #expect(AnimationFrameDecoder.aheadCount(width: 0, height: 0) == 3)
    }
}

/// Writes a GIF with two frames of 0.05 seconds whose NETSCAPE block says to repeat `repeats` more times
/// (so it plays repeats + 1 times). ImageIO's writer leaves the block out for a loop count of 1, so the count
/// is written into the block's bytes
func writeGIF(_ url: URL, netscapeRepeats repeats: UInt16) throws -> URL {
    _ = try writeGIF(url, loopCount: 0)
    var data = try Data(contentsOf: url)
    let marker = try #require(data.range(of: Data("NETSCAPE2.0".utf8)))
    // The sub-block: size 3, ID 1, then the repeat count (little-endian; 0 is forever)
    let count = marker.upperBound + 2
    try #require(data[marker.upperBound] == 3 && data[marker.upperBound + 1] == 1)
    data[count] = UInt8(repeats & 0xFF)
    data[count + 1] = UInt8(repeats >> 8)
    try data.write(to: url)
    return url
}

/// Writes a GIF with two frames of `delay` seconds (loopCount: how many times the file says it plays, 0 forever.
/// ImageIO writes no NETSCAPE block for 1, which per the GIF spec means it plays once)
func writeGIF(_ url: URL, loopCount: Int = 0, delay: Double = 0.05) throws -> URL {
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
    CGImageDestinationSetProperties(destination,
                                    [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loopCount]] as CFDictionary)
    for _ in 0..<2 {
        CGImageDestinationAddImage(destination, try TestImage.make(width: 40, height: 20),
                                   [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(destination))
    return url
}

/// The frame indices received, in order (frames arrive on the main queue)
private final class FrameCounter {
    var indices: [Int] = []
}

/// An image's pixels as premultiplied RGBA bytes in sRGB, to compare images whatever their own layout
private func rgba(_ image: CGImage) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return pixels
}

