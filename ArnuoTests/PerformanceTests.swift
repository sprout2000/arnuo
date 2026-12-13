import Foundation
import Testing
@testable import Arnuo

/// Timings for folders with thousands of images. Off by default (it takes a while and writes thousands of files);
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
}
