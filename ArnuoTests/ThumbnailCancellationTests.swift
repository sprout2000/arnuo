import AppKit
import Testing
@testable import Arnuo

/// Loading of thumbnails that went out of view is cancelled
@MainActor
@Suite("Thumbnail cancellation")
struct ThumbnailCancellationTests {
    @Test("When cancelled, it isn't loaded, and it's made the next time it's requested")
    func cancelledRequestIsSkipped() async throws {
        let folder = try TemporaryFolder()
        let url = try folder.writeImage("a.png")
        // Use a key with a different modification date so it doesn't mix with other tests' cache
        let modified = Date(timeIntervalSince1970: Double.random(in: 0..<1_000_000_000))

        // A main actor Task doesn't start until this test awaits, so it can be cancelled reliably before it starts
        let task = Task { await Thumbnailer.thumbnail(for: url, modified: modified) }
        task.cancel()
        #expect(await task.value == nil)

        // A cancelled one isn't left in the cache, and it's made when requested again
        let thumbnail = await Thumbnailer.thumbnail(for: url, modified: modified)
        #expect(thumbnail != nil)
    }
}
