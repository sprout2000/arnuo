import Foundation
import Testing
@testable import Arnuo

/// The one rule for where a listed image is after the folder changed (FileTracker),
/// used by the folder reread and by Move to Trash and Resize Image
@Suite("Tracking files")
struct FileTrackerTests {
    private let folder = URL(fileURLWithPath: "/tmp/album", isDirectory: true)
    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private func listing(_ files: [String: UInt64]) -> ListedFiles {
        ListedFiles(files: files.keys.sorted().map(file),
                    identifiers: Dictionary(uniqueKeysWithValues: files.map { (file($0.key), $0.value) }))
    }
    private func location(of name: String, from earlier: [String: UInt64], to now: [String: UInt64]) -> String? {
        FileTracker(from: listing(earlier), to: listing(now)).location(of: file(name))?.lastPathComponent
    }

    @Test("An unchanged image stays at its name")
    func unchanged() {
        #expect(location(of: "a.png", from: ["a.png": 1, "b.png": 2], to: ["a.png": 1, "b.png": 2]) == "a.png")
    }

    @Test("A renamed image is at its new name")
    func renamed() {
        #expect(location(of: "a.png", from: ["a.png": 1, "b.png": 2], to: ["z.png": 1, "b.png": 2]) == "z.png")
    }

    @Test("When two names are swapped, each image is at the other name")
    func swapped() {
        let earlier: [String: UInt64] = ["a.png": 1, "b.png": 2], now: [String: UInt64] = ["a.png": 2, "b.png": 1]
        #expect(location(of: "a.png", from: earlier, to: now) == "b.png")
        #expect(location(of: "b.png", from: earlier, to: now) == "a.png")
    }

    @Test("An image renamed over another is at that name, and the one it replaced is gone")
    func renamedOverAnother() {
        let earlier: [String: UInt64] = ["a.png": 1, "b.png": 2], now: [String: UInt64] = ["b.png": 1]
        #expect(location(of: "a.png", from: earlier, to: now) == "b.png")
        #expect(location(of: "b.png", from: earlier, to: now) == nil)
    }

    @Test("An image saved over by another app (a new file under its name) stays at its name")
    func savedOver() {
        #expect(location(of: "a.png", from: ["a.png": 1, "b.png": 2], to: ["a.png": 3, "b.png": 2]) == "a.png")
    }

    @Test("When the old file is kept as a backup and the image saved anew, the image stays at its name")
    func savedWithBackup() {
        let earlier: [String: UInt64] = ["a.png": 1, "b.png": 2]
        #expect(location(of: "a.png", from: earlier, to: ["a.png": 3, "a~.png": 1, "b.png": 2]) == "a.png")
        // Saved again the same way, replacing the earlier backup
        let again: [String: UInt64] = ["a.png": 4, "a~.png": 3]
        #expect(location(of: "a.png", from: ["a.png": 3, "a~.png": 1], to: again) == "a.png")
        #expect(location(of: "a~.png", from: ["a.png": 3, "a~.png": 1], to: again) == nil)
    }

    @Test("A deleted image is gone")
    func deleted() {
        #expect(location(of: "a.png", from: ["a.png": 1, "b.png": 2], to: ["b.png": 2]) == nil)
    }

    @Test("Without a file identifier, an image is found only by its name")
    func withoutIdentifier() {
        let earlier = ListedFiles(files: [file("a.png")], identifiers: [:])
        #expect(FileTracker(from: earlier, to: listing(["a.png": 1])).location(of: file("a.png")) == file("a.png"))
        #expect(FileTracker(from: earlier, to: listing(["z.png": 1])).location(of: file("a.png")) == nil)
    }

    @Test("The folder reread's renames follow the same rule")
    func renamedFilesAgree() {
        let earlier: [String: UInt64] = ["a.png": 1, "b.png": 2, "c.png": 3, "d.png": 4]
        // b and c swapped, d renamed to e, a saved anew with a backup
        let now: [String: UInt64] = ["a.png": 5, "a~.png": 1, "b.png": 3, "c.png": 2, "e.png": 4]
        let renamed = ViewerModel.renamedFiles(from: listing(earlier).files, identifiers: listing(earlier).identifiers,
                                               to: listing(now).files, identifiers: listing(now).identifiers)
        let tracker = FileTracker(from: listing(earlier), to: listing(now))
        for url in listing(earlier).files {
            let location = tracker.location(of: url)
            #expect(renamed[url] == (location == url ? nil : location))
        }
        #expect(renamed == [file("b.png"): file("c.png"), file("c.png"): file("b.png"), file("d.png"): file("e.png")])
    }
}
