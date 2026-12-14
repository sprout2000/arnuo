import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Timings for folders with thousands of images and for playing large animated GIFs.
/// Off by default (it takes a while and writes thousands of files);
/// run with the ARNUO_PERF environment variable, e.g.
/// `TEST_RUNNER_ARNUO_PERF=1 xcodebuild test -scheme Arnuo -only-testing:ArnuoTests/PerformanceTests`.
/// Each step prints a `[perf]` line with the time it took
@MainActor
@Suite("Performance", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["ARNUO_PERF"] != nil))
struct PerformanceTests {
    /// Makes a folder of `count` small PNG images (copies of one image, so making them is quick)
    private func makeFolder(count: Int) throws -> TemporaryFolder {
        let folder = try TemporaryFolder()
        let source = try folder.writeImage("source.png", width: 64, height: 48)
        for i in 0..<count {
            try FileManager.default.copyItem(at: source, to: folder.file(String(format: "IMG_%05d.png", i)))
        }
        try FileManager.default.removeItem(at: source)
        return folder
    }

    /// Runs `body`, prints how long it took and returns its result
    private func measure<T>(_ label: String, count: Int, _ body: () throws -> T) rethrows -> T {
        let clock = ContinuousClock()
        var result: T?
        let elapsed = try clock.measure { result = try body() }
        report(label, count: count, elapsed)
        return result!
    }

    private func report(_ label: String, count: Int, _ elapsed: Duration) {
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let name = label.padding(toLength: 32, withPad: " ", startingAt: 0)
        print("[perf] \(String(format: "%5d", count)) images  \(name) \(String(format: "%9.2f", ms)) ms")
    }

    @Test("Opening and moving through a large folder", arguments: [1000, 5000])
    func largeFolder(count: Int) async throws {
        let folder = try makeFolder(count: count)
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        let middle = folder.file(String(format: "IMG_%05d.png", count / 2))

        // Listing the folder alone (reading the directory, filtering and sorting by name)
        let listing = measure("listFolder", count: count) { ViewerModel.listFolder(folder.url) }
        #expect(listing?.files.count == count)

        // Opening an image (lists the folder on the main thread for a local folder)
        let opened = measure("open(url:)", count: count) { model.open(url: middle) }
        #expect(opened)
        #expect(model.files.count == count)

        // Moving to the next image, 100 times
        measure("next() x100", count: count) {
            for _ in 0..<100 { model.next() }
        }
        #expect(model.index == count / 2 + 100)

        // Selecting from the thumbnail strip
        measure("select() x100", count: count) {
            for i in 0..<100 { model.select((i * 37) % count) }
        }

        // The watcher's reread when nothing changed in the images (e.g. Finder writing .DS_Store)
        let unchanged = ViewerModel.listFolder(folder.url)
        measure("applyFolderListing (no change)", count: count) { model.applyFolderListing(unchanged) }

        // A file added by another app: rereading the folder and applying the result
        try folder.writeImage("ZZZ_added.png")
        let reread = measure("listFolder (after add)", count: count) { ViewerModel.listFolder(folder.url) }
        measure("applyFolderListing (1 added)", count: count) { model.applyFolderListing(reread) }
        #expect(model.files.count == count + 1)

        // Removing one image from the list (e.g. after moving it to the Trash)
        // (the files are deleted too, so the folder watcher's reread doesn't add them back)
        let one = model.files[1]
        try FileManager.default.removeItem(at: one)
        measure("removeFromList (1)", count: count) { model.removeFromList(one) }
        #expect(model.files.count == count)

        // Removing 100 images at once
        let hundred = Array(model.files[2..<102])
        for url in hundred { try FileManager.default.removeItem(at: url) }
        measure("removeFromList (100)", count: count) { model.removeFromList(hundred) }
        #expect(model.files.count == count - 100)

        // Checking every image's contents in the background (time until all are checked)
        model.validatedFiles = [:]
        let clock = ContinuousClock()
        let start = clock.now
        model.validateFilesInBackground()
        while model.validatedFiles.count < model.files.count, clock.now - start < .seconds(300) {
            try await Task.sleep(for: .milliseconds(20))
        }
        report("validation (all files)", count: count, clock.now - start)
        #expect(model.validatedFiles.count == model.files.count)

        // Making the thumbnails the strip shows first (about 30 around the current image)
        let around = Array(model.files[max(0, (model.index ?? 0) - 15)..<min(model.files.count, (model.index ?? 0) + 15)])
        let thumbStart = clock.now
        for url in around { _ = await Thumbnailer.thumbnail(for: url) }
        report("30 thumbnails (uncached)", count: count, clock.now - thumbStart)
    }

    @Test("Breakdown of listing and applying a large folder", arguments: [5000])
    func breakdown(count: Int) throws {
        let folder = try makeFolder(count: count)

        // Reading the directory alone, with the same prefetched keys as listFolder
        let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey,
                                      .fileIdentifierKey]
        let urls = try measure("contentsOfDirectory", count: count) {
            try FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        }
        let keySet = Set(keys)
        measure("resourceValues (all files)", count: count) {
            for url in urls { _ = try? url.resourceValues(forKeys: keySet) }
        }

        // Sorting by name, comparing Swift Strings and NSStrings
        let names = urls.map(\.lastPathComponent).shuffled()
        measure("sort names (String)", count: count) {
            _ = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        let nsNames = names.map { $0 as NSString }
        measure("sort names (NSString)", count: count) {
            _ = nsNames.sorted { $0.localizedStandardCompare($1 as String) == .orderedAscending }
        }
        let listing = try #require(measure("listFolder", count: count) { ViewerModel.listFolder(folder.url) })

        // Comparing and hashing the URLs the folder listing returns (NSURL-backed), which listFolder made again from paths before
        let urlsAgain = try FileManager.default.contentsOfDirectory(
            at: folder.url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        measure("compare two lists (folder URLs)", count: count) { _ = urls == urlsAgain }
        measure("Set of the list (folder URLs)", count: count) { _ = Set(urls) }

        // The basic steps applying a listing goes through, each over every image (with listFolder's URLs)
        let other = try #require(ViewerModel.listFolder(folder.url))
        measure("compare two lists", count: count) { _ = listing.files == other.files }
        measure("compare two date tables", count: count) { _ = listing.dates == other.dates }
        measure("Set of the list", count: count) { _ = Set(listing.files) }
        measure("renamedFiles", count: count) {
            _ = ViewerModel.renamedFiles(from: listing.files, identifiers: listing.identifiers,
                                         to: other.files, identifiers: other.identifiers)
        }
        measure("look up every date", count: count) {
            for url in listing.files { _ = listing.dates[url] }
        }
    }

    // MARK: - Animated GIF

    /// Writes a GIF of `frames` frames of 0.05 seconds, each different (shapes in random colors on a gradient),
    /// so decoding a frame is real work, not a run of one color that LZW packs into almost nothing
    private func writeLargeGIF(_ url: URL, width: Int, height: Int, frames: Int) throws {
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil))
        CGImageDestinationSetProperties(destination,
                                        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var generator = SystemRandomNumberGenerator()
        for frame in 0..<frames {
            let context = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let shade = CGFloat(frame) / CGFloat(frames)
            let colors = [CGColor(red: shade, green: 0.3, blue: 1 - shade, alpha: 1),
                          CGColor(red: 1 - shade, green: 0.8, blue: shade, alpha: 1)] as CFArray
            let gradient = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                                                   locations: nil))
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
            for _ in 0..<300 {
                context.setFillColor(red: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator),
                                     blue: .random(in: 0...1, using: &generator), alpha: 1)
                let size = CGFloat.random(in: 10...CGFloat(width) / 8, using: &generator)
                context.fillEllipse(in: CGRect(x: .random(in: 0...CGFloat(width), using: &generator),
                                               y: .random(in: 0...CGFloat(height), using: &generator),
                                               width: size, height: size))
            }
            CGImageDestinationAddImage(destination, try #require(context.makeImage()),
                                       [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.05]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
    }

    /// The CPU time the calling thread has used so far (user + system). Called on the main actor, it's the main thread's
    private func threadCPUTime() -> Duration {
        let thread = pthread_mach_thread_np(pthread_self())   // Not a new port reference: nothing to deallocate
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return .zero }
        func duration(_ time: time_value_t) -> Duration {
            .seconds(Int64(time.seconds)) + .microseconds(Int64(time.microseconds))
        }
        return duration(info.user_time) + duration(info.system_time)
    }

    /// What the main thread did during a window of time
    private struct MainThreadLoad {
        var cpu: Duration
        var wall: Duration
        /// How late 5 ms sleeps on the main actor woke up: a busy main thread wakes them late
        var maxLag: Duration
        var p95Lag: Duration
        var frames: Int
    }

    /// Watches the main thread for `seconds` while the canvas does whatever it's doing (playing or paused)
    private func measureMainThread(_ canvas: CanvasView, seconds: Int) async throws -> MainThreadLoad {
        let clock = ContinuousClock()
        let tick = Duration.milliseconds(5)
        let startFrames = canvas.shownFrameCount
        let startCPU = threadCPUTime()
        let start = clock.now
        var lags: [Duration] = []
        while clock.now - start < .seconds(seconds) {
            let before = clock.now
            try await Task.sleep(for: tick)
            lags.append(max(.zero, clock.now - before - tick))
        }
        let wall = clock.now - start
        let cpu = threadCPUTime() - startCPU
        lags.sort()
        return MainThreadLoad(cpu: cpu, wall: wall, maxLag: lags.last ?? .zero,
                              p95Lag: lags.isEmpty ? .zero : lags[lags.count * 95 / 100],
                              frames: canvas.shownFrameCount - startFrames)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private func reportLoad(_ label: String, size: String, _ load: MainThreadLoad) {
        let cpu = milliseconds(load.cpu)
        let wall = milliseconds(load.wall)
        let name = label.padding(toLength: 10, withPad: " ", startingAt: 0)
        print("[perf] GIF \(size)  \(name) main CPU \(String(format: "%7.1f", cpu)) ms"
              + " (\(String(format: "%4.1f", cpu / wall * 100))%)"
              + "  lag max \(String(format: "%6.1f", milliseconds(load.maxLag))) ms"
              + "  p95 \(String(format: "%5.1f", milliseconds(load.p95Lag))) ms"
              + "  frames \(load.frames) (\(String(format: "%4.1f", Double(load.frames) / wall * 1000)) fps)")
    }

    /// The main thread's load while a large animated GIF plays, against the same canvas paused: its CPU time,
    /// how late it answers, and how many of the file's 20 frames a second actually reach the screen.
    /// The frames are decoded and converted to the window's colors in the background (AnimationFrameDecoder),
    /// so playing should take little more of the main thread than being paused.
    /// The canvas is in a window, so updateLayer runs for each frame as it does in the app
    @Test("Main thread load while a large animated GIF plays", arguments: [(1500, 1000), (4000, 3000)])
    func animatedGIFMainThreadLoad(width: Int, height: Int) async throws {
        let folder = try TemporaryFolder()
        let url = folder.file("large.gif")
        let clock = ContinuousClock()
        let writeStart = clock.now
        try writeLargeGIF(url, width: width, height: height, frames: 20)
        let size = "\(width)x\(height)".padding(toLength: 10, withPad: " ", startingAt: 0)
        print("[perf] GIF \(size)  written in \(String(format: "%.0f", milliseconds(clock.now - writeStart))) ms"
              + " (20 frames of 0.05 s, \(try FileManager.default.attributesOfItem(atPath: url.path)[.size] ?? 0) bytes)")

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let canvas = CanvasView(frame: window.contentLayoutRect)
        window.contentView = canvas
        window.orderFrontRegardless()
        canvas.source = .init(url: url, modified: nil)
        for _ in 0..<1500 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(canvas.hasImage)
        #expect(canvas.isAnimating)

        // Let it settle into playing (the first frames are decoded as they're first needed)
        try await Task.sleep(for: .milliseconds(500))
        let playing = try await measureMainThread(canvas, seconds: 3)
        reportLoad("playing", size: size, playing)
        #expect(playing.frames > 0)

        canvas.isAnimationPaused = true
        // Let a frame that was already on its way finish, so it isn't counted against the paused canvas
        try await Task.sleep(for: .milliseconds(300))
        let paused = try await measureMainThread(canvas, seconds: 3)
        reportLoad("paused", size: size, paused)
        #expect(paused.frames == 0)
    }
}
