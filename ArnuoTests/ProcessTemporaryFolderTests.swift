import Darwin
import Foundation
import Testing
@testable import Arnuo

/// Per-process temporary folders (copies for sharing and of edited originals), and removing those left behind
@Suite("Process temporary folders")
struct ProcessTemporaryFolderTests {
    @Test("Only the folders of processes no longer running are removed, so another Arnuo running keeps its files")
    func removesOnlyFoldersOfEndedProcesses() throws {
        let folder = try TemporaryFolder()
        let root = try folder.makeFolder("ArnuoShare")
        let own = String(getpid())
        for name in [own, "111", "222", "3F2504E0-4F89-11D3-9A0C-0305E82C3301", "0", "-5"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: root.appendingPathComponent(name).appendingPathComponent("copy.jpg"))
        }
        try Data("x".utf8).write(to: root.appendingPathComponent("loose.jpg"))   // A file put straight in it

        // 222 is still running; 111 has ended
        ProcessTemporaryFolder.removeLeftovers(in: root, isRunning: { $0 == 222 })

        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == [own, "222"].sorted())
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(own).appendingPathComponent("copy.jpg").path))
    }

    @Test("A folder that doesn't exist yet is fine")
    func missingRootIsFine() throws {
        let folder = try TemporaryFolder()
        ProcessTemporaryFolder.removeLeftovers(in: folder.url.appendingPathComponent("none"))
    }

    @Test("Whether a process is running: this one is, an ID no process uses isn't")
    func runningProcesses() {
        #expect(ProcessTemporaryFolder.isRunning(getpid()))
        #expect(!ProcessTemporaryFolder.isRunning(99_999_999))
    }
}
