import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

/// Dragging a thumbnail out to other apps
@MainActor
@Suite("Thumbnail drag")
struct ThumbnailDragTests {
    @Test("A thumbnail drag carries the image file's URL, so Finder copies it under its own name")
    func dragCarriesFileURL() async throws {
        let folder = try TemporaryFolder()
        // A name whose extension isn't the contents' own type's (a JPEG would be saved as "photo.jpg.jpeg"
        // if the contents were handed over instead)
        let url = try folder.writeImage("photo.jpg", type: .jpeg)
        let item = ThumbnailStrip.dragItem(for: url)
        #expect(item.registeredTypeIdentifiers.contains(UTType.fileURL.identifier))

        let loaded: URL? = await withCheckedContinuation { continuation in
            _ = item.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL) as URL?)
            }
        }
        #expect(loaded?.standardizedFileURL == url.standardizedFileURL)
    }
}
