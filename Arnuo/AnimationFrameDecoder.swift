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
/// The main actor says when it has taken a frame (frameShown), which lets the next one be decoded: at most
/// `aheadCount` frames wait, so a large image doesn't fill memory with frames decoded far ahead.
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
    private let queue = DispatchQueue(label: "Arnuo.AnimationFrameDecoder", qos: .userInitiated)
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
            // Reading a file into memory (see makeSource) can take a while on a network volume: not when already
            // stopped, and nothing more when stopped meanwhile
            guard !isCancelled, let source = Self.makeSource(url) else { return }
            // Stopped while reading: the image may no longer be shown, so don't keep what was read for it
            // (if it's still shown, playing again reads it once more)
            if isCancelled {
                Self.lastRead.release(openedAs: url.path)
                return
            }
            var next = index % frameCount
            var failures = 0
            while true {
                guard takePlace() else { return }
                let image = autoreleasepool { Self.decodeFrame(source, at: next, orientation: orientation,
                                                                  colorSpace: colorSpace) }
                if isCancelled { return }
                if let image {
                    failures = 0
                    let frame = Frame(index: next, image: image)
                    DispatchQueue.main.async { MainActor.assumeIsolated { deliver(frame) } }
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

    /// Files at most this large on a disk that can be ejected are read into memory to play (see makeSource).
    /// Larger ones are played from the file: reading them first would hold back the start of playback, and they're rare
    static let maxReadIntoMemory = 64 * 1024 * 1024

    /// The source the frames are decoded from. No cache in it: each frame is drawn into its own bitmap, and the
    /// source keeping every decoded frame too would hold the whole animation in memory.
    /// A source made from the URL keeps the file mapped for as long as it plays, so a disk holding it couldn't be
    /// ejected ("in use by Arnuo"). A file on a disk that can be ejected (external, removable or network) is read
    /// into memory instead, unless it's larger than maxReadIntoMemory. Files on the Mac's own disk are still mapped
    /// (nothing to eject). For an image opened through a symbolic link, the file it points to is the one that counts
    /// - Parameter readsIntoMemory: Whether to read the file into memory (by default, if it's on a disk that can be
    ///   ejected; tests set it)
    nonisolated static func makeSource(_ url: URL, readsIntoMemory: Bool? = nil) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        // The link's own size and disk would be read otherwise (a link is a few bytes, and may be on another disk)
        let file = url.resolvingSymlinksInPath()
        if readsIntoMemory ?? isOnEjectableVolume(file), let data = readIntoMemory(file, openedAs: url) {
            return CGImageSourceCreateWithData(data as CFData, options)
        }
        return CGImageSourceCreateWithURL(url as CFURL, options)
    }

    /// The file's contents if it's at most maxReadIntoMemory. The last file read is kept, so playback that's
    /// paused and resumed (a new decoder each time) doesn't read it again: it's used again only while the file is
    /// the same one (path, size, modification date and file identifier), until the image is no longer shown
    /// (see LastRead.release)
    /// - Parameter openedAs: The URL the image was opened with (for a link, the link), by which it's released
    nonisolated static func readIntoMemory(_ file: URL, openedAs: URL? = nil) -> Data? {
        // Read afresh: a URL keeps the resource values it read before
        let fresh = URL(fileURLWithPath: file.path)
        guard let values = try? fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey,
                                                              .fileIdentifierKey]),
              let size = values.fileSize, size <= maxReadIntoMemory else { return nil }
        let key = ReadFile(path: file.path, size: size, date: values.contentModificationDate,
                           identifier: values.fileIdentifier)
        if let data = lastRead.data(for: key) { return data }
        guard let data = try? Data(contentsOf: fresh) else { return nil }
        lastRead.keep(data, for: key, openedAs: (openedAs ?? file).path)
        return data
    }

    /// Which file a read was of
    struct ReadFile: Equatable, Sendable {
        let path: String
        let size: Int
        let date: Date?
        let identifier: UInt64?
    }

    /// The last file read into memory, shared by the decoders (one entry, so it holds at most maxReadIntoMemory).
    /// It's released when the image it's for is no longer shown, so it doesn't stay in memory after that
    /// @unchecked Sendable: its state is guarded by the lock
    final class LastRead: @unchecked Sendable {
        private let lock = NSLock()
        private var file: ReadFile?
        private var openedPath: String?
        private var data: Data?

        func data(for key: ReadFile) -> Data? {
            lock.withLock { file == key ? data : nil }
        }

        func keep(_ newData: Data, for key: ReadFile, openedAs path: String) {
            lock.withLock {
                file = key
                openedPath = path
                data = newData
            }
        }

        /// Lets go of the kept contents if they're for the image opened with this path (another image's are kept)
        func release(openedAs path: String) {
            lock.withLock {
                guard openedPath == path else { return }
                file = nil
                openedPath = nil
                data = nil
            }
        }

        /// Whether contents are kept for the image opened with this path (for tests)
        func holds(openedAs path: String) -> Bool {
            lock.withLock { openedPath == path && data != nil }
        }
    }

    static let lastRead = LastRead()

    /// Whether the file is on a disk that can be ejected or unmounted: external, removable or on a network.
    /// If it can't be told, not (the file is then mapped, as before)
    nonisolated static func isOnEjectableVolume(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsEjectableKey,
                                                            .volumeIsRemovableKey, .volumeIsLocalKey]) else { return false }
        return values.volumeIsEjectable == true || values.volumeIsRemovable == true
            || values.volumeIsInternal == false || values.volumeIsLocal == false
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
        guard let frame = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let shown = CanvasView.displayFrame(frame, orientation: orientation)
        // displayFrame renders a new bitmap when it turns or scales the frame, in the frame's colors.
        // Draw it again only if it isn't a bitmap yet or isn't in the screen's colors
        if shown !== frame, colorSpace == nil || shown.colorSpace == colorSpace { return shown }
        return decoded(shown, colorSpace: colorSpace)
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
