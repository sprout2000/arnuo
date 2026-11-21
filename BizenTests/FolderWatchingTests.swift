import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 表示中のフォルダの見張り（ファイルが増えた・消えた・書き換えられた）
@MainActor
@Suite("Folder watching")
struct FolderWatchingTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// a.png・b.png・c.png の 3 枚が入ったフォルダを用意する
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false   // テストのファイルを「最近開いたファイル」に並べない
        folder.closesBeforeRemoval(model)     // 後片付けで、フォルダを消す前に画像を閉じる
    }

    private var names: [String] { model.files.map(\.lastPathComponent) }
    private var currentName: String? { model.currentURL?.lastPathComponent }

    /// フォルダの見張りが変化に気づいて、条件を満たすまで待つ（最大 3 秒）
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("フォルダに画像が増えたら、一覧に加わる（名前順の位置に入る）")
    func addedImageAppears() async throws {
        model.open(url: folder.file("b.png"))
        try folder.writeImage("ab.png")
        try await waitUntil { names.count == 4 }

        #expect(names == ["a.png", "ab.png", "b.png", "c.png"])
        #expect(currentName == "b.png")   // 表示中の画像は変わらない
    }

    @Test("画像以外のファイルが増えても、一覧には加わらない")
    func addedNonImageIsIgnored() async throws {
        model.open(url: folder.file("b.png"))
        try folder.writeText("note.txt", "memo")
        try folder.writeImage("d.png")   // 見張りが動いたことを確かめるため、画像も 1 枚足す
        try await waitUntil { names.count == 4 }

        #expect(names == ["a.png", "b.png", "c.png", "d.png"])
    }

    @Test("表示中でない画像が消えたら、黙って一覧から外す")
    func removedOtherImageDisappears() async throws {
        model.open(url: folder.file("b.png"))
        try FileManager.default.removeItem(at: folder.file("c.png"))
        try await waitUntil { names.count == 2 }

        #expect(names == ["a.png", "b.png"])
        #expect(currentName == "b.png")
    }

    @Test("表示中の画像が消えたら、次の画像を表示する")
    func removedCurrentImageShowsNext() async throws {
        model.open(url: folder.file("b.png"))
        try FileManager.default.removeItem(at: folder.file("b.png"))
        try await waitUntil { names.count == 2 }

        #expect(names == ["a.png", "c.png"])
        #expect(currentName == "c.png")
    }

    @Test("画像が書き換えられたら、更新日時が新しくなる（サムネイルを作り直すため）")
    func overwrittenImageUpdatesDate() async throws {
        model.open(url: folder.file("a.png"))
        let url = try #require(model.files.first { $0.lastPathComponent == "b.png" })
        let before = try #require(model.modificationDates[url])

        // 更新日時がはっきり変わるように、少し時間を置いてから書き換える
        try await Task.sleep(for: .milliseconds(1100))
        try folder.writeImage("b.png", width: 30, height: 30)
        try await waitUntil { (model.modificationDates[url] ?? before) > before }

        let after = try #require(model.modificationDates[url])
        #expect(after > before)
        #expect(names == ["a.png", "b.png", "c.png"])   // 一覧はそのまま
    }
}
