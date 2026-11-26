import Foundation
import Testing
@testable import Bizen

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

    @Test("1 枚だけ選んでも、まだ並べて表示しない")
    func oneImageIsNotComparison() {
        model.toggleCompare(url("a.png"))
        #expect(model.compareSelection.count == 1)
        #expect(!model.isComparing)
    }

    @Test("2 枚選ぶと並べて表示し、もう一度押すと外れる")
    func twoImagesStartComparison() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(model.isComparing)
        model.toggleCompare(url("c.png"))
        #expect(!model.isComparing)
        #expect(model.compareSelection.map(\.lastPathComponent) == ["a.png"])
    }

    @Test("4 枚まで選べて、5 枚目は選べない")
    func selectionIsLimitedToFour() {
        for name in ["a.png", "b.png", "c.png", "d.png"] {
            model.toggleCompare(url(name))
        }
        #expect(model.isCompareSelectionFull)
        model.toggleCompare(url("e.png"))
        #expect(model.compareSelection.count == ViewerModel.maxCompareCount)
        #expect(!model.compareSelection.contains(url("e.png")))
    }

    @Test("並べる順番は、選んだ順ではなく一覧の順")
    func compareURLsFollowListOrder() {
        model.toggleCompare(url("d.png"))
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        #expect(compareNames == ["a.png", "c.png", "d.png"])
    }

    @Test("Esc（比較をやめる）で、選んだ画像がすべて外れる")
    func endComparisonClearsSelection() {
        model.toggleCompare(url("a.png"))
        model.toggleCompare(url("c.png"))
        model.endComparison()
        #expect(model.compareSelection.isEmpty)
        #expect(!model.isComparing)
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
        model.toggleCompare(url("a.png"))
        model.thumbnailTapped(3)   // d.png
        #expect(compareNames == ["a.png", "d.png"])
        #expect(model.currentURL?.lastPathComponent == "b.png")   // 表示中の画像は変わらない
        model.thumbnailTapped(0)   // a.png を外す
        #expect(model.compareSelection.map(\.lastPathComponent) == ["d.png"])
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
        model.toggleCompare(url("d.png"))
        model.removeFromList(url("c.png"))
        #expect(compareNames == ["a.png", "d.png"])
        #expect(model.isComparing)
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
