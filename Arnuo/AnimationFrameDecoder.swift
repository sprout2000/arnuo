import CoreGraphics
import Foundation
import ImageIO

/// Decodes an animated image's frames (GIF, APNG, animated WebP) in order on a background queue, a few ahead
/// of the one on screen, and hands each one to the main actor ready to put on a layer.
///
/// CGAnimateImageAtURLWithBlock delivers its frames on the main queue and decodes them there too, which took a
/// third of the main thread for a 1500 × 1000 GIF and more than half for a 4000 × 3000 one, and still fell behind
/// the file's frame rate. Here ImageIO still composites the frames (CGImageSourceCreateImageAtIndex), but the
/// decoding, the EXIF orientation, any scaling down and the conversion to the window's color space all happen
/// off the main thread. The frame handed over is a plain bitmap already in the screen's colors, so Core Animation
/// has nothing left to do with it on the main thread: given an sRGB frame on a P3 display, it converted every
/// frame there, which took 31 ms for each 4000 × 3000 frame.
///
/// Reading a frame and converting it to the window's colors run on two serial queues, one after the other, so
/// one frame is converted while the next is read. ImageIO reads a GIF's frames one after another (each is drawn
/// over the one before), so reading can't be split across threads, but the conversion can run beside it: for a
/// 4000 × 3000 GIF on an M4, reading a frame into a bitmap takes about 75 ms and converting it about 27 ms. Done one
/// after the other they held playback to about 11 frames a second; side by side, about 13.
///
/// The main actor says when it has taken a frame (frameShown), which lets the next one be decoded: at most
/// `aheadCount` frames wait or are on their way, so a large image doesn't fill memory with frames decoded far ahead.
/// @unchecked Sendable: the state that changes (freePlaces, cancelled) is guarded by the condition
final class AnimationFrameDecoder: @unchecked Sendable {
    /// A decoded frame and its index in the file
    struct Frame: @unchecked Sendable {
        let index: Int
        let image: CGImage
    }

    private let url: URL
    private let frameCount: Int
    private let orientation: Int
    /// The color space frames are drawn into: the window's, or nil to keep each frame's own
    private let colorSpace: CGColorSpace?
    /// Reads the frames in order (ImageIO composites each over the one before)
    private let queue = DispatchQueue(label: "Arnuo.AnimationFrameDecoder", qos: .userInitiated)
    /// Converts each frame read to the screen's colors and hands it over, in the order they were read
    private let convertQueue = DispatchQueue(label: "Arnuo.AnimationFrameDecoder.convert", qos: .userInitiated)
    /// Guards freePlaces and cancelled, and wakes the decoder when either changes.
    /// (Not a DispatchSemaphore: one released while its count is below where it started traps)
    private let condition = NSCondition()
    /// How many more frames may be decoded before one is shown
    private var freePlaces: Int
    private var cancelled = false

    /// The memory the frames waiting to be shown may take, which sets how many are decoded ahead
    static let aheadBudget = 96 * 1024 * 1024
    /// At most this many frames are decoded ahead (enough to ride out one slow frame)
    static let maxAhead = 3

    /// How many frames to decode ahead for frames of this size: as many as fit in aheadBudget, between 1 and maxAhead
    nonisolated static func aheadCount(width: Int, height: Int) -> Int {
        let bytes = max(1, width) * max(1, height) * 4
        return min(maxAhead, max(1, aheadBudget / bytes))
    }

    init(url: URL, frameCount: Int, orientation: Int, colorSpace: CGColorSpace? = nil, aheadCount: Int) {
        self.url = url
        self.frameCount = frameCount
        self.orientation = orientation
        self.colorSpace = colorSpace
        freePlaces = max(1, aheadCount)
    }

    private var isCancelled: Bool {
        condition.withLock { cancelled }
    }

    /// Waits for a free place and takes it. false once cancelled
    private func takePlace() -> Bool {
        condition.withLock {
            while freePlaces == 0 && !cancelled { condition.wait() }
            guard !cancelled else { return false }
            freePlaces -= 1
            return true
        }
    }

    /// Frees a place, waking the decoder if it's waiting for one
    private func freePlace() {
        condition.withLock {
            freePlaces += 1
            condition.signal()
        }
    }

    /// Starts decoding from frame `index`, going round to frame 0 after the last one, until cancelled.
    /// `deliver` runs on the main actor for each frame, in order
    func start(at index: Int, deliver: @escaping @MainActor @Sendable (Frame) -> Void) {
        let frameCount = frameCount
        guard frameCount > 0 else { return }
        queue.async { [self] in
            // No cache in the source: each frame is drawn into its own bitmap below, and the source keeping
            // every decoded frame too would hold the whole animation in memory
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return }
            var next = index % frameCount
            var failures = 0
            while true {
                guard takePlace() else { return }
                let read = autoreleasepool { Self.readFrame(source, at: next, orientation: orientation) }
                if isCancelled { return }
                if let read {
                    failures = 0
                    let index = next
                    let colorSpace = colorSpace
                    // The place stays taken until the main actor shows the frame (or it's dropped when cancelled)
                    convertQueue.async { [self] in
                        let image = autoreleasepool { Self.finishFrame(read, colorSpace: colorSpace) }
                        if isCancelled { return }
                        let frame = Frame(index: index, image: image)
                        DispatchQueue.main.async { MainActor.assumeIsolated { deliver(frame) } }
                    }
                } else {
                    // A frame that can't be read is skipped (its place is free again).
                    // If none can be read, stop rather than spin
                    freePlace()
                    failures += 1
                    if failures >= frameCount { return }
                }
                next = (next + 1) % frameCount
            }
        }
    }

    /// The main actor has taken a frame to show: one more may be decoded
    func frameShown() {
        freePlace()
    }

    /// Stops decoding. A frame already on its way to the main actor still arrives; the caller ignores it
    func cancel() {
        condition.withLock {
            cancelled = true
            condition.signal()   // Wake the decoder if it's waiting for a place, so it sees it was cancelled
        }
    }

    /// Reads frame `index` composited by ImageIO, turned to the EXIF orientation, scaled down to fit the GPU,
    /// and decoded into a bitmap in `colorSpace` (nil: the frame's own)
    nonisolated static func decodeFrame(_ source: CGImageSource, at index: Int, orientation: Int,
                                        colorSpace: CGColorSpace? = nil) -> CGImage? {
        readFrame(source, at: index, orientation: orientation).map { finishFrame($0, colorSpace: colorSpace) }
    }

    /// The first half of decodeFrame, on the reading queue: frame `index` composited by ImageIO, turned to the
    /// EXIF orientation, scaled down to fit the GPU, and drawn into a bitmap in its own colors, so its pixels are
    /// decoded here and not when the converting queue draws it. (Copying the pixel data out of ImageIO's image
    /// would decode it with no extra draw, but ImageIO then keeps every decoded frame in the source:
    /// over 1 GB for a 4000 × 3000 GIF)
    nonisolated static func readFrame(_ source: CGImageSource, at index: Int, orientation: Int) -> CGImage? {
        guard let frame = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let shown = CanvasView.displayFrame(frame, orientation: orientation)
        // displayFrame renders a new bitmap when it turns or scales the frame
        return shown !== frame ? shown : decoded(frame)
    }

    /// The second half of decodeFrame, on the converting queue: the frame drawn again in `colorSpace`
    /// unless it's already in it (nil: kept in its own)
    nonisolated static func finishFrame(_ frame: CGImage, colorSpace: CGColorSpace? = nil) -> CGImage {
        if colorSpace == nil || frame.colorSpace == colorSpace { return frame }
        return decoded(frame, colorSpace: colorSpace)
    }

    /// Draws the image into a bitmap in the layout the GPU takes as is (premultiplied BGRA), converting it to
    /// `colorSpace` (nil, or one that isn't RGB: the image's own RGB color space, or sRGB), so nothing is
    /// decoded or converted on the main thread when it's put on a layer
    nonisolated static func decoded(_ image: CGImage, colorSpace target: CGColorSpace? = nil) -> CGImage {
        let colorSpace = target.flatMap { $0.model == .rgb ? $0 : nil }
            ?? image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: info) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    /// How long each frame is shown, in seconds, as ImageIO reads them: for GIF, a frame of 0 or 0.01 seconds
    /// is already given 0.1 seconds, as browsers and NSImage do. A duration that can't be read is 0.1 seconds
    nonisolated static func frameDurations(_ source: CGImageSource) -> [Double] {
        (0..<CGImageSourceGetCount(source)).map { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            let webP = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            let duration = gif?[kCGImagePropertyGIFDelayTime] as? Double
                ?? png?[kCGImagePropertyAPNGDelayTime] as? Double
                ?? webP?[kCGImagePropertyWebPDelayTime] as? Double
                ?? 0
            return duration > 0 ? duration : 0.1
        }
    }
}
