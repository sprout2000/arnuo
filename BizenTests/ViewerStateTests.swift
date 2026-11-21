import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 表示の回転・前後に移れるか・サムネイル一覧・スライドショー・閉じる、などの状態
@MainActor
@Suite("Viewer state")
struct ViewerStateTests {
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

    private var currentName: String? { model.currentURL?.lastPathComponent }

    // MARK: - 回転

    @Test("右に回すと 1 ずつ増え、4 回で元に戻る")
    func rotateRightCycles() {
        model.open(url: folder.file("a.png"))
        #expect(model.currentRotation == 0)
        for expected in [1, 2, 3, 0] {
            model.rotateRight()
            #expect(model.currentRotation == expected)
        }
    }

    @Test("左に回すと、0 から 3 になる")
    func rotateLeftWraps() {
        model.open(url: folder.file("a.png"))
        model.rotateLeft()
        #expect(model.currentRotation == 3)
        model.rotateRight()
        #expect(model.currentRotation == 0)
    }

    @Test("回した向きは画像ごとに覚えていて、戻ってきたら同じ向きになる")
    func rotationIsPerImage() {
        model.open(url: folder.file("a.png"))
        model.rotateRight()
        model.next()
        #expect(model.currentRotation == 0)   // b.png は回していない
        model.rotateLeft()
        model.previous()
        #expect(model.currentRotation == 1)   // a.png は右に 1 回
        model.next()
        #expect(model.currentRotation == 3)   // b.png は左に 1 回
    }

    @Test("画像を開いていなければ、回しても何も起きない")
    func rotateWithoutImage() {
        let empty = ViewerModel()
        empty.rotateRight()
        #expect(empty.currentRotation == 0)
    }

    // MARK: - 前後に移れるか

    @Test("最初の画像では前へ、最後の画像では次へ移れない")
    func canGoAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(!model.canGoPrevious)
        #expect(model.canGoNext)
        model.next()
        #expect(model.canGoPrevious)
        #expect(model.canGoNext)
        model.next()
        #expect(model.canGoPrevious)
        #expect(!model.canGoNext)
    }

    @Test("画像を開いていなければ、前へも次へも移れない")
    func cannotGoWithoutImage() {
        let empty = ViewerModel()
        #expect(!empty.canGoNext)
        #expect(!empty.canGoPrevious)
    }

    // MARK: - サムネイル一覧

    @Test("サムネイル一覧を出したり消したりできる")
    func toggleThumbnails() {
        model.open(url: folder.file("a.png"))
        let initial = model.showThumbnails
        model.toggleThumbnails()
        #expect(model.showThumbnails == !initial)
        model.toggleThumbnails()
        #expect(model.showThumbnails == initial)
    }

    @Test("画像を開いていなければ、サムネイル一覧は出せない")
    func noThumbnailsWithoutImage() {
        let empty = ViewerModel()
        empty.toggleThumbnails()
        #expect(!empty.showThumbnails)
    }

    @Test("スライドショー中は、サムネイル一覧を出し入れできない")
    func noThumbnailToggleDuringSlideshow() {
        model.open(url: folder.file("a.png"))
        let initial = model.showThumbnails
        model.startSlideshow()
        defer { model.stopSlideshow() }

        model.toggleThumbnails()
        #expect(model.showThumbnails == initial)
    }

    @Test("一覧の画像をすべて外すと、サムネイル一覧も消える")
    func thumbnailsHideWhenListIsEmpty() {
        model.open(url: folder.file("a.png"))
        if !model.showThumbnails { model.toggleThumbnails() }
        for url in model.files { model.removeFromList(url) }
        #expect(!model.showThumbnails)
    }

    // MARK: - スライドショー

    @Test("スライドショーを始めて、止められる")
    func startAndStopSlideshow() {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        #expect(model.isSlideshowRunning)
        model.stopSlideshow()
        #expect(!model.isSlideshowRunning)
    }

    @Test("スライドショー中に画像が 1 枚になったら、スライドショーは止まる")
    func slideshowStopsWithSingleImage() {
        model.open(url: folder.file("a.png"))
        model.startSlideshow()
        model.removeFromList(folder.fileInList("b.png", of: model))
        #expect(model.isSlideshowRunning)    // まだ 2 枚ある
        model.removeFromList(folder.fileInList("c.png", of: model))
        #expect(!model.isSlideshowRunning)   // 1 枚になったので止まる
    }

    // MARK: - 開く・閉じる

    @Test("画像を開くと、一覧の画像の更新日時を覚える")
    func openRecordsModificationDates() {
        model.open(url: folder.file("b.png"))
        #expect(model.modificationDates.count == 3)
        for url in model.files {
            #expect(model.modificationDates[url] != nil)
        }
    }

    @Test("別のフォルダの画像を開くと、一覧がそのフォルダのものに変わる")
    func openAnotherFolderReplacesList() throws {
        let other = try TemporaryFolder()
        other.closesBeforeRemoval(model)
        let x = try other.writeImage("x.png")
        try other.writeImage("y.png")
        model.open(url: folder.file("a.png"))

        withExtendedLifetime(other) {   // 確かめ終わるまで、フォルダを消さない
            model.open(url: x)
            #expect(model.files.map(\.lastPathComponent) == ["x.png", "y.png"])
            #expect(currentName == "x.png")
        }
    }

    @Test("閉じると、一覧も表示中の画像もなくなり、スライドショーも止まる")
    func closeResetsEverything() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        model.close()
        #expect(model.files.isEmpty)
        #expect(model.currentURL == nil)
        #expect(model.modificationDates.isEmpty)
        #expect(!model.isSlideshowRunning)
    }

    // MARK: - ズームの状態

    @Test("ズームの状態は、変わったものだけを更新する")
    func zoomStateUpdates() {
        let zoom = ZoomState()
        zoom.update(scale: 0.5, minScale: 0.25, maxScale: 4)
        #expect(zoom.scale == 0.5)
        #expect(zoom.minScale == 0.25)
        #expect(zoom.maxScale == 4)
    }

    @Test("ズームを操作するたびに、操作した回数が増える（縮尺が変わらなくても）")
    func userZoomCountIncrements() {
        let zoom = ZoomState()
        #expect(zoom.userZoomCount == 0)
        zoom.noteUserZoom()
        zoom.noteUserZoom()
        #expect(zoom.userZoomCount == 2)
        #expect(zoom.scale == 1)   // 縮尺は変わらない
    }
}

private extension TemporaryFolder {
    /// 一覧に入っている URL（/private/var/… のように、書き方が file(_:) と違うことがあるため）
    @MainActor
    func fileInList(_ name: String, of model: ViewerModel) -> URL {
        model.files.first { $0.lastPathComponent == name } ?? file(name)
    }
}
