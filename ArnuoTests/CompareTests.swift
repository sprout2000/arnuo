import Foundation
import Testing
@testable import Arnuo

/// 比較表示（サムネイルのチェックボックスで選んだ画像を並べる）
@MainActor
@Suite("Compare")
struct CompareTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// a.png〜e.png の 5 枚が入ったフォルダを用意し、b.png を開く
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png", "d.png", "e.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false   // テストのファイルを「最近開いたファイル」に並べない
        folder.closesBeforeRemoval(model)     // 後片付けで、フォルダを消す前に画像を閉じる
        model.open(url: folder.file("b.png"))
    }

    private func url(_ name: String) -> URL {
        model.files.first { $0.lastPathComponent == name }!
    }

    private var compareNames: [String] { model.compareURLs.map(\.lastPathComponent) }

    // MARK: - 選ぶ・外す

    @Test("表示中の画像だけを選んでも、比較は始まらない")
    func currentImageAloneIsNotSelected() {
        model.toggleCompare(url("b.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
    }

    @Test("ほかの画像を選ぶと、表示中の画像も選ばれ、サムネイルの順に 2 枚が並ぶ")
    func selectingAnotherImageAddsCurrentImage() {
        model.toggleCompare(url("d.png"))
        #expect(model.isComparing)
        #expect(compareNames == ["b.png", "d.png"])
    }

    @Test("並べる順番は、選んだ順ではなく、サムネイルの順")
    func compareURLsFollowFileOrder() {
        model.toggleCompare(url("d.png"))
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(compareNames == ["a.png", "b.png", "c.png", "d.png"])
    }

    @Test("4 枚まで選べて、5 枚目は選べない")
    func selectionIsLimitedToFour() {
        for name in ["a.png", "c.png", "d.png"] {
            model.toggleCompare(url(name))
        }
        #expect(model.isCompareSelectionFull)
        model.toggleCompare(url("e.png"))
        #expect(model.compareSelection.count == ViewerModel.maxCompareCount)
        #expect(!model.compareSelection.contains(url("e.png")))
    }

    @Test("外して 1 枚だけ残ったら、比較をやめて、残った画像を表示する")
    func lastRemainingImageIsShown() {
        model.toggleCompare(url("d.png"))   // b.png と d.png
        model.toggleCompare(url("a.png"))   // b.png・d.png・a.png
        model.toggleCompare(url("b.png"))
        #expect(compareNames == ["a.png", "d.png"])
        model.toggleCompare(url("a.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("Esc（比較をやめる）で、選んだ画像がすべて外れ、表示していた画像に戻る")
    func endComparisonClearsSelection() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.endComparison()
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("表示していた画像を外してから Esc を押すと、並べていたいちばん左の画像を表示する")
    func endComparisonAfterRemovingCurrentImage() {
        model.toggleCompare(url("d.png"))   // b.png と d.png
        model.toggleCompare(url("a.png"))   // b.png・d.png・a.png
        model.toggleCompare(url("b.png"))   // 表示していた b.png を外す → a.png・d.png
        model.endComparison()
        #expect(model.compareSelection.isEmpty)
        #expect(model.currentURL?.lastPathComponent == "a.png")
    }

    // MARK: - サムネイルのクリック

    @Test("比較する画像を選んでいないときは、サムネイルのクリックでその画像を表示する")
    func tapShowsImageWithoutSelection() {
        model.thumbnailTapped(3)
        #expect(model.currentURL?.lastPathComponent == "d.png")
        #expect(model.compareSelection.isEmpty)
    }

    @Test("比較する画像を選んでいる間は、サムネイルのクリックで選ぶ・外すを切り替える")
    func tapTogglesWhileSelecting() {
        model.toggleCompare(url("a.png"))   // b.png と a.png
        model.thumbnailTapped(3)            // d.png を足す
        #expect(compareNames == ["a.png", "b.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")   // 表示中の画像は変わらない
        model.thumbnailTapped(0)            // a.png を外す
        #expect(compareNames == ["b.png", "d.png"])
    }

    // MARK: - 比較表示中に使えないもの

    @Test("比較表示中は、前後に移動しない")
    func navigationIsDisabledWhileComparing() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(!model.canGoNext)
        #expect(!model.canGoPrevious)
        model.next()
        model.previous()
        #expect(model.currentURL?.lastPathComponent == "b.png")
        #expect(model.neighborForSwipe(1) == nil)
    }

    @Test("比較表示中は、回転・共有・スライドショーを使えない")
    func otherActionsAreDisabledWhileComparing() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.rotateRight()
        #expect(model.currentRotation == 0)
        #expect(model.shareURL == nil)
        model.startSlideshow()
        #expect(!model.isSlideshowRunning)
    }

    @Test("比較をやめると、共有できるようになる")
    func shareIsAvailableAfterComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.endComparison()
        #expect(model.shareURL == url("b.png"))
    }

    // MARK: - 一覧の変化

    @Test("一覧から外れた画像は、比較の対象からも外れる")
    func removedImageLeavesComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.removeFromList(url("c.png"))
        #expect(compareNames == ["a.png", "b.png"])
        #expect(model.isComparing)
    }

    @Test("一覧から外れて 1 枚しか残らなければ、比較をやめて、残った画像を表示する")
    func comparisonEndsWhenOneImageRemains() {
        model.toggleCompare(url("a.png"))     // b.png と a.png
        model.removeFromList(url("a.png"))
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("何枚かをまとめて一覧から外すと、表示中の画像が外れたときは、1 枚ずつ外したときと同じ位置の画像を表示する")
    func removeSeveralFromList() {
        model.removeFromList([url("b.png"), url("c.png"), url("e.png")])   // 表示中の b.png も外れる
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "d.png")
    }

    @Test("まとめて外して、比べていた画像が 1 枚だけ残ったら、比較をやめて、その画像を表示する")
    func removeSeveralWhileComparing() {
        model.toggleCompare(url("e.png"))     // b.png と e.png
        model.removeFromList([url("a.png"), url("b.png")])
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "e.png")
    }

    @Test("表示していた画像が一覧から外れて 1 枚しか残らなければ、次の画像ではなく、残った比較の画像を表示する")
    func remainingComparedImageIsShownAfterRemovingCurrent() {
        model.toggleCompare(url("e.png"))     // b.png と e.png
        model.removeFromList(url("b.png"))
        #expect(!model.isComparing)
        #expect(model.currentURL?.lastPathComponent == "e.png")   // 隣の c.png ではない
    }

    @Test("画像を閉じると、比較の対象もなくなる")
    func closeClearsComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.close()
        #expect(model.compareSelection.isEmpty)
    }

    // MARK: - 並べ方

    @Test("2 枚と 3 枚は横 1 列、4 枚は 2 × 2 に並べる")
    func layoutRows() {
        let urls = (1...4).map { URL(fileURLWithPath: "/tmp/\($0).png") }
        #expect(CompareView.rows(of: Array(urls.prefix(2))).map(\.count) == [2])
        #expect(CompareView.rows(of: Array(urls.prefix(3))).map(\.count) == [3])
        #expect(CompareView.rows(of: urls).map(\.count) == [2, 2])
    }
}
