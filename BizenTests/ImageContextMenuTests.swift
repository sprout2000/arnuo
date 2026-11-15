import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Bizen

/// 表示中の画像の右クリックメニュー
@MainActor
@Suite("Image context menu")
struct ImageContextMenuTests {
    let model = ViewerModel()

    init() {
        model.addsToRecentDocuments = false
    }

    // MARK: - メニュー

    @Test("画像を開いていないときは、メニューを出さない")
    func noMenuWithoutImage() {
        #expect(model.makeImageContextMenu() == nil)
    }

    @Test("メニューには、3つの項目がアイコンつきで並ぶ")
    func menuItems() throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        let menu = try #require(model.makeImageContextMenu())
        let items = menu.items.filter { !$0.isSeparatorItem }
        #expect(items.count == 3)
        // allSatisfy や contains(where:) を #expect の中に直接書くと、マクロの展開で
        // 「try が必要」というエラーになるので、先に結果を出しておく
        let allHaveIcons = items.allSatisfy { $0.image != nil }
        let hasSeparator = menu.items.contains { $0.isSeparatorItem }   // ゴミ箱の前の区切り線
        #expect(allHaveIcons)
        #expect(hasSeparator)
        #expect(items.last?.isEnabled == true)
    }

    @Test("メニューを複製しても、項目を選ぶと処理が動く")
    func menuItemsWorkAfterCopy() throws {
        // AppKit は右クリックのメニューを表示するときに、項目を複製することがある
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        model.open(url: try folder.writeImage("a.png"))

        let menu = try #require(model.makeImageContextMenu())
        let copied = try #require(menu.copy() as? NSMenu)
        // 「Finder で表示」「ゴミ箱に移す」（共有は macOS が受け持つので除く）
        let ours = copied.items.filter { $0.representedObject is MenuAction }
        #expect(ours.count == 2)
        for item in ours {
            let target = try #require(item.target as? NSObject)
            let action = try #require(item.action)
            #expect(target.responds(to: action))
            // NSObject の perform(_:)（performSelector:）と取り違えていないこと
            #expect(action == #selector(MenuActionTarget.runAction(_:)))
        }
    }

    @Test("スライドショー中は、メニューを出さない")
    func noMenuDuringSlideshow() throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        let url = try folder.writeImage("a.png")
        try folder.writeImage("b.png")
        model.open(url: url)
        model.startSlideshow()
        defer { model.stopSlideshow() }

        #expect(model.isSlideshowRunning)
        #expect(model.makeImageContextMenu() == nil)
    }

    @Test("スライドショーを止めると、またメニューを出す")
    func menuAfterSlideshow() throws {
        let folder = try TemporaryFolder()
        folder.closesBeforeRemoval(model)
        let url = try folder.writeImage("a.png")
        try folder.writeImage("b.png")
        model.open(url: url)
        model.startSlideshow()
        model.stopSlideshow()

        #expect(model.makeImageContextMenu() != nil)
    }
}
