import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Arnuo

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

    // MARK: - ファイルの名前を変えたとき

    /// フォルダの見張りが変化に気づいて読み直すまで待つ（最大 3 秒）
    private func waitUntilFile(named name: String) async throws {
        for _ in 0..<60 where !model.files.contains(where: { $0.lastPathComponent == name }) {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("表示中の画像の名前を変えても、同じ画像を表示し続け、回した向きも引き継ぐ")
    func keepsCurrentImageAfterFileRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("b.png"))
        model.rotateRight()

        try FileManager.default.moveItem(at: root.file("b.png"), to: root.file("z.png"))
        try await waitUntilFile(named: "z.png")

        #expect(model.files.map(\.lastPathComponent) == ["a.png", "c.png", "z.png"])
        #expect(model.currentURL?.lastPathComponent == "z.png")
        #expect(model.currentRotation == 1)
    }

    @Test("比較している画像の名前を変えても、比較の対象に残る")
    func keepsComparedImageAfterFileRename() async throws {
        let root = try TemporaryFolder()
        root.closesBeforeRemoval(model)
        try root.writeImage("a.png")
        try root.writeImage("b.png")
        try root.writeImage("c.png")
        model.open(url: root.file("b.png"))
        let c = try #require(model.files.first { $0.lastPathComponent == "c.png" })
        model.toggleCompare(c)   // b.png と c.png
        #expect(model.isComparing)

        try FileManager.default.moveItem(at: root.file("c.png"), to: root.file("0.png"))
        try await waitUntilFile(named: "0.png")

        #expect(model.isComparing)
        #expect(model.compareURLs.map(\.lastPathComponent) == ["0.png", "b.png"])   // サムネイルの順
    }

    @Test("名前を変えたファイルは、ファイル ID で見分ける（増えたり消えたりしただけのファイルは対応させない）")
    func renamedFilesMatchByIdentifier() {
        let folder = URL(fileURLWithPath: "/tmp/album", isDirectory: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        let renamed = ViewerModel.renamedFiles(
            from: [file("a.png"), file("b.png"), file("c.png")],
            identifiers: [file("a.png"): 1, file("b.png"): 2, file("c.png"): 3],
            to: [file("a.png"), file("c.png"), file("d.png"), file("z.png")],
            identifiers: [file("a.png"): 1, file("c.png"): 3, file("d.png"): 4, file("z.png"): 2])
        #expect(renamed == [file("b.png"): file("z.png")])
    }
}
