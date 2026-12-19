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

    @Test("A thumbnail of an image listed through a symbolic link hands over the file it points to")
    func linkHandsOverTarget() async throws {
        let folder = try TemporaryFolder()
        let target = try folder.writeImage("real.png")
        let link = folder.url.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real.png")
        let item = ThumbnailStrip.dragItem(for: link)
        let loaded: URL? = await withCheckedContinuation { continuation in
            _ = item.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL) as URL?)
            }
        }
        #expect(loaded?.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path)
        #expect(loaded?.lastPathComponent == "real.png")
    }

    @Test("A drop that comes with the mouse button's release in Arnuo's window is Arnuo's own drag; one from another app isn't")
    func ownDragIsToldApart() throws {
        let now = ProcessInfo.processInfo.systemUptime
        func mouseUp(window: Int, at time: TimeInterval) -> NSEvent? {
            NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: time,
                               windowNumber: window, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        }
        // A thumbnail dragged from the strip and let go over the window
        #expect(ThumbnailStrip.isOwnDrag(dropEvent: mouseUp(window: 42, at: now)))
        // From another app: Arnuo handles no mouse event of its own then
        let other = try #require(NSEvent.otherEvent(with: .appKitDefined, location: .zero, modifierFlags: [],
                                                    timestamp: now, windowNumber: 0, context: nil, subtype: 0,
                                                    data1: 0, data2: 0))
        #expect(!ThumbnailStrip.isOwnDrag(dropEvent: other))
        #expect(!ThumbnailStrip.isOwnDrag(dropEvent: nil))
        // An earlier click in the window isn't this drop's
        #expect(!ThumbnailStrip.isOwnDrag(dropEvent: mouseUp(window: 42, at: now - 5)))
        // Nor a click just before a file is dragged in from a background Finder window
        #expect(!ThumbnailStrip.isOwnDrag(dropEvent: mouseUp(window: 42, at: now - 0.5)))
    }
}
