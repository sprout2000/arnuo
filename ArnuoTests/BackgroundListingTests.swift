import Foundation
import Testing
@testable import Arnuo

/// Opening an image in a folder that's listed in the background (folders on network volumes)
@MainActor
@Suite("Background listing")
struct BackgroundListingTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with three images, a.png to c.png, treated as a network folder
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false
        model.listsFolderInBackground = { _ in true }
        folder.closesBeforeRemoval(model)
    }

    /// Waits until the folder has been listed (up to 3 seconds)
    private func waitUntilListed() async throws {
        for _ in 0..<60 where model.files.count < 3 {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("Folders on this Mac are listed right away")
    func localFolderIsListedRightAway() {
        #expect(ViewerModel.isOnLocalVolume(folder.url))
        let local = ViewerModel()
        local.addsToRecentDocuments = false
        folder.closesBeforeRemoval(local)
        local.open(url: folder.file("b.png"))
        #expect(local.files.count == 3)
        local.close()
    }

    @Test("The opened image is shown alone first, then the other images are added, keeping it shown")
    func showsOpenedImageFirst() async throws {
        #expect(model.open(url: folder.file("b.png")))
        #expect(model.files.count == 1)
        #expect(model.currentURL?.lastPathComponent == "b.png")

        try await waitUntilListed()
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("A rotation set while the folder is being listed is kept")
    func keepsRotationWhileListing() async throws {
        model.open(url: folder.file("b.png"))
        model.rotateRight()
        try await waitUntilListed()
        #expect(model.files.count == 3)
        #expect(model.currentRotation == 1)
    }

    @Test("If another image is opened meanwhile, the earlier listing isn't used")
    func laterOpenWins() async throws {
        let other = try TemporaryFolder()
        try other.writeImage("x.png")
        other.closesBeforeRemoval(model)
        model.open(url: folder.file("b.png"))
        model.listsFolderInBackground = { _ in false }
        model.open(url: other.file("x.png"))
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.files.map(\.lastPathComponent) == ["x.png"])
        #expect(model.currentURL?.lastPathComponent == "x.png")
    }
}
