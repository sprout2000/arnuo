import AppKit
import Testing
@testable import Bizen

/// 画像のウィンドウでのキー操作
@MainActor
@Suite("Key handling")
struct KeyHandlingTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    // キーコード
    private let escape: UInt16 = 53
    private let left: UInt16 = 123
    private let right: UInt16 = 124
    private let delete: UInt16 = 51

    /// a.png〜e.png の 5 枚が入ったフォルダを用意し、c.png を開く
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png", "d.png", "e.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: folder.file("c.png"))
    }

    private var currentName: String? { model.currentURL?.lastPathComponent }

    private func url(_ name: String) -> URL {
        model.files.first { $0.lastPathComponent == name }!
    }

    /// キーを押す（文字のキーは characters に、その文字を入れる）
    @discardableResult
    private func press(_ keyCode: UInt16, _ characters: String? = nil,
                       _ modifiers: NSEvent.ModifierFlags = [], repeat isARepeat: Bool = false) -> Bool {
        model.handleKey(ViewerModel.KeyPress(keyCode: keyCode, characters: characters,
                                             modifierFlags: modifiers, isARepeat: isARepeat), in: nil)
    }

    // MARK: - 前後の画像

    @Test("J で次の画像、K で前の画像")
    func jAndK() {
        #expect(press(38, "j"))
        #expect(currentName == "d.png")
        #expect(press(40, "k"))
        #expect(currentName == "c.png")
    }

    @Test("ウィンドウに合わせて表示しているときは、← → で前後の画像へ移る")
    func arrowsNavigateWhenFitted() {
        #expect(press(right))
        #expect(currentName == "d.png")
        #expect(press(left))
        #expect(currentName == "c.png")
    }

    @Test("⌘← ⌘→ でも前後の画像へ移る")
    func commandArrowsNavigate() {
        #expect(press(right, nil, .command))
        #expect(currentName == "d.png")
        #expect(press(left, nil, .command))
        #expect(currentName == "c.png")
    }

    @Test("H でサムネイル一覧を出したり隠したりする")
    func hTogglesThumbnails() {
        let before = model.showThumbnails
        #expect(press(4, "h"))
        #expect(model.showThumbnails != before)
    }

    @Test("⌘Delete を押し続けたときのキーリピートは、ここで止める（何枚もゴミ箱へ移さない）")
    func commandDeleteRepeatIsIgnored() {
        #expect(press(delete, nil, .command, repeat: true))
        #expect(FileManager.default.fileExists(atPath: url("c.png").path))
    }

    @Test("何もしていないときの Esc は、ほかに渡す")
    func escapeWithNothingToEnd() {
        #expect(!press(escape))
    }

    @Test("ほかの修飾キーが付いたキーは、ほかに渡す")
    func otherModifiersArePassedOn() {
        #expect(!press(38, "j", .option))
        #expect(currentName == "c.png")
    }

    // MARK: - 比較表示中

    @Test("比較表示中の Esc で、比較をやめる")
    func escapeEndsComparison() {
        model.toggleCompare(url("a.png"))
        #expect(model.isComparing)
        #expect(press(escape))
        #expect(!model.isComparing)
    }

    @Test("比較表示中は、← → J K で前後に移動しない")
    func noNavigationWhileComparing() {
        model.toggleCompare(url("a.png"))
        #expect(press(right))   // キーは受け取るが、何もしない
        press(38, "j")
        press(right, nil, .command)
        #expect(currentName == "c.png")
        #expect(model.isComparing)
    }

    @Test("比較表示中の ⌘C はコピーせず、ほかに渡す")
    func commandCWhileComparing() {
        model.toggleCompare(url("a.png"))
        #expect(!press(8, "c", .command))
    }

    // MARK: - 編集中

    @Test("編集中は、キー操作をすべて編集画面に任せる")
    func editingPassesKeysOn() {
        model.startEditing()
        #expect(model.isEditing)
        #expect(!press(38, "j"))
        #expect(!press(right))
        #expect(!press(escape))
        #expect(!press(8, "c", .command))
        #expect(currentName == "c.png")
        #expect(model.isEditing)
    }
}
