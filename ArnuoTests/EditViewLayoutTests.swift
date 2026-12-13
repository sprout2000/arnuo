import AppKit
import Testing
@testable import Arnuo

/// Image layout and markup position conversion in the editor
@Suite("Edit view layout")
struct EditViewLayoutTests {
    private func isClose(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 0.0001 && abs(a.y - b.y) < 0.0001
    }

    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        isClose(a.origin, b.origin) && abs(a.width - b.width) < 0.0001 && abs(a.height - b.height) < 0.0001
    }

    // MARK: - Fitting the image to the area

    @Test("A landscape image fills the width and is centered vertically")
    func fitWideImage() {
        let rect = EditLayout.fittedRect(CGSize(width: 400, height: 200),
                                          in: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(isClose(rect, CGRect(x: 0, y: 75, width: 300, height: 150)))
    }

    @Test("A portrait image fills the height and is centered horizontally")
    func fitTallImage() {
        let rect = EditLayout.fittedRect(CGSize(width: 200, height: 400),
                                          in: CGRect(x: 0, y: 0, width: 300, height: 300))
        #expect(isClose(rect, CGRect(x: 75, y: 0, width: 150, height: 300)))
    }

    @Test("In an area with margins, it's centered within it (small images are enlarged to fit)")
    func fitInsetArea() {
        let area = CGRect(x: 0, y: 0, width: 548, height: 448).insetBy(dx: 24, dy: 24)   // 500 × 400
        let rect = EditLayout.fittedRect(CGSize(width: 100, height: 100), in: area)
        #expect(isClose(rect, CGRect(x: 74, y: 24, width: 400, height: 400)))
    }

    @Test("Nothing is placed for an image or area without a size")
    func fitEmpty() {
        #expect(EditLayout.fittedRect(.zero, in: CGRect(x: 0, y: 0, width: 300, height: 300)) == .zero)
        #expect(EditLayout.fittedRect(CGSize(width: 100, height: 100), in: .zero) == .zero)
    }

    // MARK: - Converting markup positions

    @Test("Without a crop, relative positions in the image convert directly to positions in the on-screen image")
    func mappingWithoutCrop() {
        let mapping = MarkupMapping(imageRect: CGRect(x: 100, y: 50, width: 400, height: 300),
                                    crop: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0, y: 0)), CGPoint(x: 100, y: 50)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 1, y: 1)), CGPoint(x: 500, y: 350)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 300, y: 200)))
    }

    @Test("With a crop, positions convert so the cropped area fills the on-screen image")
    func mappingWithCrop() {
        // Only the right half is shown
        let mapping = MarkupMapping(imageRect: CGRect(x: 100, y: 50, width: 400, height: 300),
                                    crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.5, y: 0)), CGPoint(x: 100, y: 50)))
        #expect(isClose(mapping.viewPoint(CGPoint(x: 0.75, y: 0.5)), CGPoint(x: 300, y: 200)))
        // Converting back from the screen position to the image gives the original
        #expect(isClose(mapping.imagePoint(CGPoint(x: 300, y: 200)), CGPoint(x: 0.75, y: 0.5)))
        #expect(isClose(mapping.imagePoint(mapping.viewPoint(CGPoint(x: 0.6, y: 0.3))), CGPoint(x: 0.6, y: 0.3)))
    }

    @Test("The on-screen length of the uncropped image's long side, used for the line width")
    func longestSide() {
        let cropped = MarkupMapping(imageRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                    crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        #expect(abs(cropped.longestSide - 800) < 0.0001)   // The uncropped width is 400 ÷ 0.5
        let whole = MarkupMapping(imageRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                                  crop: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(abs(whole.longestSide - 400) < 0.0001)
    }

    @Test("The Crop & Rotate tab shows the whole image, other tabs the cropped area")
    @MainActor
    func displayedCropPerTab() throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.crop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
        session.tab = .crop
        #expect(session.displayedCrop == CGRect(x: 0, y: 0, width: 1, height: 1))
        for tab in [EditTab.adjust, .filter, .markup, .background] {
            session.tab = tab
            #expect(session.displayedCrop == CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6))
        }
    }

    @Test("Markup follows the geometry the preview was drawn with, until the new preview arrives")
    @MainActor
    func markupFollowsPreview() async throws {
        let folder = try TemporaryFolder()
        let session = EditSession(url: try folder.writeImage("a.png", width: 400, height: 200), quarterTurns: 0)
        session.tab = .markup
        try await waitUntil { session.previewGeometry == session.currentGeometry }
        #expect(session.isPreviewOriented)

        // Right after cropping, the preview still shows the whole image
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let half = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        session.settings.crop = half
        #expect(session.displayedCrop == whole)
        try await waitUntil { session.displayedCrop == half }

        // Right after rotating, markup can't be drawn until the preview is turned too
        session.tab = .crop
        session.rotate(by: 1)
        #expect(!session.isPreviewOriented)
        try await waitUntil { session.isPreviewOriented }
    }

    /// Waits until the condition holds (up to 5 seconds)
    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }
}
