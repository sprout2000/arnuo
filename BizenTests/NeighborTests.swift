import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 前後の画像（先読みする画像・2本指スワイプで移れる画像）
@MainActor
@Suite("Neighbors")
struct NeighborTests {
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

    /// 先読みする画像の名前（並びは「次・前」）
    private var prefetchNames: [String] {
        model.prefetchCandidates().map(\.url.lastPathComponent)
    }

    // MARK: - 先読みする画像

    @Test("真ん中の画像では、次と前の画像を先読みする")
    func prefetchNextAndPrevious() {
        model.open(url: folder.file("b.png"))
        #expect(prefetchNames == ["c.png", "a.png"])
    }

    @Test("最初の画像では次だけ、最後の画像では前だけを先読みする")
    func prefetchAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(prefetchNames == ["b.png"])
        model.open(url: folder.file("c.png"))
        #expect(prefetchNames == ["b.png"])
    }

    @Test("スライドショー中は、最後の画像の次として最初の画像を先読みする")
    func prefetchWrapsDuringSlideshow() {
        model.open(url: folder.file("c.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }

        #expect(model.isSlideshowRunning)
        #expect(prefetchNames == ["a.png", "b.png"])
    }

    @Test("先読みする画像には、更新日時も付いている（書き換えられたら読み直すため）")
    func prefetchIncludesModificationDate() throws {
        model.open(url: folder.file("b.png"))
        let candidates = model.prefetchCandidates()
        #expect(candidates.count == 2)
        for candidate in candidates {
            #expect(candidate.modified == model.modificationDates[candidate.url])
        }
    }

    @Test("画像が1枚だけなら、先読みしない")
    func noPrefetchForSingleImage() throws {
        let single = try TemporaryFolder()
        single.closesBeforeRemoval(model)
        let only = try single.writeImage("only.png")
        withExtendedLifetime(single) {   // 確かめ終わるまで、フォルダを消さない
            model.open(url: only)
            #expect(model.prefetchCandidates().isEmpty)
        }
    }

    @Test("画像を開いていなければ、先読みしない")
    func noPrefetchWithoutImage() {
        let empty = ViewerModel()
        #expect(empty.prefetchCandidates().isEmpty)
    }

    // MARK: - 2本指スワイプで移れる画像

    @Test("真ん中の画像では、前後どちらにもスワイプで移れる")
    func swipeNeighborsInMiddle() {
        model.open(url: folder.file("b.png"))
        #expect(model.neighborForSwipe(1)?.url.lastPathComponent == "c.png")
        #expect(model.neighborForSwipe(-1)?.url.lastPathComponent == "a.png")
    }

    @Test("最初と最後の画像では、その先にはスワイプで移れない")
    func noSwipeNeighborBeyondEnds() {
        model.open(url: folder.file("a.png"))
        #expect(model.neighborForSwipe(-1) == nil)
        #expect(model.neighborForSwipe(1) != nil)
        model.open(url: folder.file("c.png"))
        #expect(model.neighborForSwipe(1) == nil)
        #expect(model.neighborForSwipe(-1) != nil)
    }

    @Test("スワイプで移れる画像には、回した回数も付いている")
    func swipeNeighborIncludesRotation() {
        model.open(url: folder.file("c.png"))
        model.rotateRight()
        model.previous()   // b.png へ
        #expect(model.neighborForSwipe(1)?.quarterTurns == 1)    // c.png は右に 1 回
        #expect(model.neighborForSwipe(-1)?.quarterTurns == 0)   // a.png は回していない
    }

    @Test("スワイプすると、前後の画像へ移る")
    func swipeMovesToNeighbor() {
        model.open(url: folder.file("b.png"))
        #expect(model.swipe(1))
        #expect(currentName == "c.png")
        #expect(model.swipe(-1))
        #expect(model.swipe(-1))
        #expect(currentName == "a.png")
    }

    @Test("端の画像では、その先へスワイプしても移らない")
    func swipeStopsAtEnds() {
        model.open(url: folder.file("a.png"))
        #expect(!model.swipe(-1))
        #expect(currentName == "a.png")
    }

    @Test("スライドショー中は、スワイプで移れない")
    func noSwipeDuringSlideshow() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }

        #expect(model.neighborForSwipe(1) == nil)
        #expect(model.neighborForSwipe(-1) == nil)
        #expect(!model.swipe(1))
        #expect(currentName == "b.png")
    }
}
