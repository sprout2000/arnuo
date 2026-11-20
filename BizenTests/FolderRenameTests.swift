import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 表示中の画像のフォルダの名前が変わったり、移動されたりしたとき
@MainActor
@Suite("Folder rename")
struct FolderRenameTests {
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }

    /// フォルダの見張りが変化に気づいて読み直すまで待つ（最大 3 秒）
    private func waitUntilFolder(is name: String) async throws {
        for _ in 0..<60 where model.currentURL?.deletingLastPathComponent().lastPathComponent != name {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("フォルダの名前を変えても、一覧と表示中の画像はそのまま")
    func keepsListAfterRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        try root.writeImage("album/c.png")
        model.open(url: root.file("album/b.png"))
        #expect(model.files.count == 3)

        try FileManager.default.moveItem(at: album, to: root.file("renamed"))
        try await waitUntilFolder(is: "renamed")

        #expect(model.files.count == 3)
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == "renamed")
        // allSatisfy を #expect の中に直接書くと、マクロの展開でエラーになるので、先に結果を出す
        let allExist = model.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        #expect(allExist)
    }

    @Test("フォルダを別の場所へ移動しても、一覧と表示中の画像はそのまま")
    func keepsListAfterMove() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.makeFolder("other")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        model.open(url: root.file("album/a.png"))

        try FileManager.default.moveItem(at: album, to: root.file("other/moved"))
        try await waitUntilFolder(is: "moved")

        #expect(model.files.count == 2)
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.currentURL?.deletingLastPathComponent().lastPathComponent == "moved")
    }

    @Test("フォルダの名前を変えても、回した向きはそのまま")
    func keepsRotationAfterRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        let album = try root.makeFolder("album")
        try root.writeImage("album/a.png")
        try root.writeImage("album/b.png")
        model.open(url: root.file("album/a.png"))
        model.rotateRight()
        model.next()          // b.png は 2 回まわす
        model.rotateRight()
        model.rotateRight()

        try FileManager.default.moveItem(at: album, to: root.file("renamed"))
        try await waitUntilFolder(is: "renamed")

        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.currentRotation == 2)
        model.previous()      // a.png へ戻る
        #expect(model.currentURL?.lastPathComponent == "a.png")
        #expect(model.currentRotation == 1)
    }
}
