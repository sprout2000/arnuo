import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 画像を開く・前後に移動する・一覧から外す
@MainActor
@Suite("Navigation")
struct NavigationTests {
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

    @Test("画像を開くと、同じフォルダの画像が一覧になり、開いた画像が選ばれる")
    func openListsFolder() {
        #expect(model.open(url: folder.file("b.png")))
        #expect(model.files.map(\.lastPathComponent) == ["a.png", "b.png", "c.png"])
        #expect(currentName == "b.png")
    }

    @Test("次へ・前へで移動する")
    func nextAndPrevious() {
        model.open(url: folder.file("b.png"))
        model.next()
        #expect(currentName == "c.png")
        model.previous()
        model.previous()
        #expect(currentName == "a.png")
    }

    @Test("最後の画像で「次へ」を押しても、最初には戻らない")
    func nextStopsAtLastImage() {
        model.open(url: folder.file("c.png"))
        #expect(!model.canGoNext)
        model.next()
        #expect(currentName == "c.png")
    }

    @Test("最初の画像で「前へ」を押しても、最後には戻らない")
    func previousStopsAtFirstImage() {
        model.open(url: folder.file("a.png"))
        #expect(!model.canGoPrevious)
        model.previous()
        #expect(currentName == "a.png")
    }

    @Test("サムネイルで選んだ画像を表示する")
    func selectShowsImage() {
        model.open(url: folder.file("a.png"))
        model.select(2)
        #expect(currentName == "c.png")
        model.select(99)   // 範囲外は無視する
        #expect(currentName == "c.png")
    }

    @Test("スライドショー中は、次へ・前へ・サムネイルでの選択が効かない")
    func navigationIsDisabledDuringSlideshow() {
        model.open(url: folder.file("b.png"))
        model.startSlideshow()
        defer { model.stopSlideshow() }
        #expect(model.isSlideshowRunning)

        model.next()
        model.previous()
        model.select(0)
        #expect(currentName == "b.png")
    }

    @Test("画像が 1 枚だけなら、スライドショーは始まらない")
    func slideshowNeedsTwoImages() throws {
        let single = try TemporaryFolder()
        single.closesBeforeRemoval(model)
        let url = try single.writeImage("only.png")
        withExtendedLifetime(single) {   // 確かめ終わるまで、フォルダを消さない
            model.open(url: url)
            model.startSlideshow()
            #expect(!model.isSlideshowRunning)
        }
    }

    // MARK: - 一覧から外す

    @Test("表示中より前の画像を外しても、表示中の画像は変わらない")
    func removeBeforeCurrent() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[0])
        #expect(model.files.map(\.lastPathComponent) == ["b.png", "c.png"])
        #expect(currentName == "b.png")
    }

    @Test("表示中より後ろの画像を外しても、表示中の画像は変わらない")
    func removeAfterCurrent() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[2])
        #expect(currentName == "b.png")
    }

    @Test("表示中の画像を外すと、次の画像を表示する")
    func removeCurrentShowsNext() {
        model.open(url: folder.file("b.png"))
        model.removeFromList(model.files[1])
        #expect(currentName == "c.png")
    }

    @Test("最後の画像を表示中に外すと、ひとつ前の画像を表示する")
    func removeLastShowsPrevious() {
        model.open(url: folder.file("c.png"))
        model.removeFromList(model.files[2])
        #expect(currentName == "b.png")
    }

    @Test("すべて外すと、何も表示しない")
    func removeAll() {
        model.open(url: folder.file("a.png"))
        for url in model.files {
            model.removeFromList(url)
        }
        #expect(model.files.isEmpty)
        #expect(model.currentURL == nil)
    }

    @Test("表示中の番号が一覧の範囲を外れていても、先読みで落ちない")
    func prefetchWithStaleIndex() {
        model.open(url: folder.file("b.png"))
        model.index = 99
        #expect(model.prefetchCandidates().isEmpty)
    }
}
