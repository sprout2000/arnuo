import CoreGraphics
import Foundation
import Testing
@testable import Arnuo

/// Making the editor's thumbnails (coalescing requests while making, not making again for the same content)
@MainActor
@Suite("Thumbnail maker")
struct ThumbnailMakerTests {
    /// Counts, on a background thread, how many times thumbnails were rendered
    final class RenderCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }

    /// The settings the thumbnails are based on (changed during the test), and the thumbnails received
    final class State {
        var settings = EditSettings()
        var published: [[Int: CGImage]] = []
    }

    let state: State
    let counter: RenderCounter
    let maker: ThumbnailMaker<Int>

    init() throws {
        let source = SendableImage(cgImage: try TestImage.make(width: 40, height: 20))
        let state = State(), counter = RenderCounter()
        self.state = state
        self.counter = counter
        maker = ThumbnailMaker<Int>(
            content: { .init(source: source, base: state.settings, mask: nil) },
            render: { small, _ in
                counter.increment()
                Thread.sleep(forTimeInterval: 0.05)   // So the next request arrives while a set is being made
                return [0: SendableImage(cgImage: small)]
            },
            publish: { state.published.append($0) })
    }

    /// Waits until the thumbnails are received (up to 3 seconds), then a little more so extra passes would show
    private func waitForPublished(_ count: Int) async throws {
        for _ in 0..<60 where state.published.count < count {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test("However often it's requested while making, it's made only once if the content is the same")
    func coalescesSameRequests() async throws {
        for _ in 0..<5 { maker.request() }
        try await waitForPublished(1)
        #expect(counter.count == 1)
        #expect(state.published.count == 1)
        #expect(state.published.first?[0] != nil)
    }

    @Test("If the content changes while making, it's made once more with the latest content when done")
    func remakesOnceWithLatestContent() async throws {
        maker.request()
        // While making, change the settings and request several times
        for value in [10.0, 20.0, 30.0] {
            state.settings.exposure = value
            maker.request()
        }
        try await waitForPublished(2)
        #expect(counter.count == 2)          // The first pass and one with the latest content
        #expect(state.published.count == 2)
    }

    @Test("A request after finishing isn't made again if the content is the same, and is if it changed")
    func skipsUnchangedContent() async throws {
        maker.request()
        try await waitForPublished(1)
        maker.request()                       // The same content
        try await Task.sleep(for: .milliseconds(200))
        #expect(counter.count == 1)

        state.settings.exposure = 50          // The content changed
        maker.request()
        try await waitForPublished(2)
        #expect(counter.count == 2)
    }
}
