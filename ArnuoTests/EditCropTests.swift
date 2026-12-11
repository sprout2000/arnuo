import AppKit
import Testing
@testable import Arnuo

/// Crop & Rotate in the editor: aspect ratios and the frame handles
@Suite("Edit crop")
struct EditCropTests {
    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.0001 && abs(a.minY - b.minY) < 0.0001
            && abs(a.width - b.width) < 0.0001 && abs(a.height - b.height) < 0.0001
    }

    private let minimum = EditRenderer.minimumCropSize

    // MARK: - Handles (free aspect ratio)

    @Test("Dragging the bottom right handle resizes without moving the top left")
    func dragBottomRight() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.1, dy: 0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
    }

    @Test("Doesn't extend outside the image")
    func dragStaysInsideImage() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: true, bottom: false,
                                              dx: -0.5, dy: -0.5, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.7, height: 0.7)))
    }

    @Test("Shrinking past the opposite edge stops at the minimum size")
    func dragKeepsMinimumSize() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: true, right: false, top: false, bottom: false,
                                              dx: 0.9, dy: 0, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(abs(result.width - minimum) < 0.0001)
        #expect(abs(result.maxX - 0.7) < 0.0001)
    }

    @Test("An edge handle moves only that edge")
    func dragEdgeOnly() {
        let start = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: false, top: true, bottom: false,
                                              dx: 0.3, dy: -0.1, ratio: nil, imageAspect: 1, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)))
    }

    // MARK: - Handles (fixed aspect ratio)

    @Test("With an aspect ratio, dragging a corner keeps the ratio")
    func dragKeepsRatio() {
        // Crop a landscape (2:1) image to a square. In relative terms, width ÷ height is 0.5
        let start = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: -0.1, dy: 0, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(isClose(result, CGRect(x: 0, y: 0, width: 0.4, height: 0.8)))
    }

    @Test("With an aspect ratio, stops before extending outside the image")
    func dragWithRatioStaysInside() {
        let start = CGRect(x: 0.5, y: 0, width: 0.25, height: 0.5)
        let result = EditRenderer.resizedCrop(start, left: false, right: true, top: false, bottom: true,
                                              dx: 0.5, dy: 0.5, ratio: 1, imageAspect: 2, minimum: minimum)
        #expect(result.maxX <= 1.0001 && result.maxY <= 1.0001)
        #expect(abs(result.width / result.height - 0.5) < 0.0001)
        #expect(result.minX == 0.5 && result.minY == 0)
    }

    // MARK: - Choosing the aspect ratio (editing state)

    /// Waits until the image for display is loaded (the aspect ratio calculation needs its size)
    @MainActor
    private func waitForPreview(_ session: EditSession) async throws {
        for _ in 0..<250 where session.preview == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(session.preview != nil)
    }

    @Test("Choosing an aspect ratio makes the largest crop with that ratio, and it can be switched to portrait")
    @MainActor
    func chooseAspectRatios() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("wide.png", width: 400, height: 200), quarterTurns: 0)
        try await waitForPreview(session)

        session.setAspect(.square)
        #expect(isClose(session.settings.crop, CGRect(x: 0.25, y: 0, width: 0.5, height: 1)))

        session.setAspect(.fourThree)
        #expect(isClose(session.settings.crop, CGRect(x: 1.0 / 6.0, y: 0, width: 2.0 / 3.0, height: 1)))

        session.togglePortrait()   // 3:4
        #expect(isClose(session.settings.crop, CGRect(x: 0.3125, y: 0, width: 0.375, height: 1)))

        // Rotating resets the crop to the whole image and refits the chosen ratio (portrait 3:4). The image becomes portrait (1:2)
        session.rotate(by: 1)
        #expect(isClose(session.settings.crop, CGRect(x: 0, y: 1.0 / 6.0, width: 1, height: 2.0 / 3.0)))

        // Switching to free keeps the crop as is
        let before = session.settings.crop
        session.setAspect(.free)
        #expect(session.settings.crop == before)
        #expect(session.currentCropRatio == nil)
    }

    // MARK: - Background thumbnails

    @Test("Preparing background thumbnails makes at least As Is (and the others if people or objects are found)")
    @MainActor
    func backgroundThumbnails() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        // Even if requested before the image loads, they're made once it loads
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 where session.backgroundThumbnails[.none] == nil || session.subjectState == .detecting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.backgroundThumbnails[.none] != nil)
        #expect(session.subjectState == .ready || session.subjectState == .notFound)
        #expect(session.settings.background == .none)   // Making thumbnails doesn't change the edits
    }

    @Test("Background thumbnails are made from the cropped area (the same shape as the shown image)")
    @MainActor
    func backgroundThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 portrait
        session.tab = .background
        session.prepareBackgroundThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.backgroundThumbnails[.none], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.backgroundThumbnails[.none])
        #expect(thumbnail.height > thumbnail.width)
    }

    @Test("Filter thumbnails are made from the cropped area too")
    @MainActor
    func filterThumbnailsFollowCrop() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 40, height: 20), quarterTurns: 0)
        try await waitForPreview(session)
        session.settings.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)   // 10 × 20 portrait
        session.tab = .filter
        session.scheduleFilterThumbnails()
        for _ in 0..<500 {
            if let thumbnail = session.filterThumbnails[.mono], thumbnail.height > thumbnail.width { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let thumbnail = try #require(session.filterThumbnails[.mono])
        #expect(thumbnail.height > thumbnail.width)
    }
}
