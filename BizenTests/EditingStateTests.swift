import AppKit
import Testing
@testable import Bizen

/// 編集画面を開いている間の、ほかの機能の動き
@MainActor
@Suite("Editing state")
struct EditingStateTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// a.png〜c.png の 3 枚が入ったフォルダを用意し、b.png を開く
    init() throws {
        folder = try TemporaryFolder()
        for name in ["a.png", "b.png", "c.png"] {
            try folder.writeImage(name)
        }
        model = ViewerModel()
        model.addsToRecentDocuments = false
        folder.closesBeforeRemoval(model)
        model.open(url: folder.file("b.png"))
    }

    @Test("編集を始めると、表示中の画像を、回して見ている向きから編集する")
    func startEditingUsesCurrentImageAndRotation() {
        model.rotateRight()
        model.startEditing()
        #expect(model.isEditing)
        #expect(model.editSession?.url == model.currentURL)
        #expect(model.editSession?.settings.quarterTurns == 1)
    }

    @Test("編集中は、保存・コピー・共有や、前後の画像への移動を使えない")
    func otherActionsAreDisabledWhileEditing() {
        model.startEditing()
        #expect(!model.canExport)
        #expect(model.shareURL == nil)
        #expect(!model.canGoNext)
        #expect(!model.canGoPrevious)
    }

    @Test("編集中は、前後の移動・回転・スライドショー・ゴミ箱が効かない")
    func navigationAndActionsDoNothingWhileEditing() {
        model.startEditing()
        model.next()
        model.previous()
        #expect(model.currentURL?.lastPathComponent == "b.png")
        model.rotateRight()
        #expect(model.currentRotation == 0)
        model.startSlideshow()
        #expect(!model.isSlideshowRunning)
        model.moveToTrash()
        #expect(FileManager.default.fileExists(atPath: folder.file("b.png").path))
    }

    @Test("比較表示中やスライドショー中は、編集を始めない")
    func cannotStartEditingWhileComparing() throws {
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)
        model.startEditing()
        #expect(!model.isEditing)
    }

    @Test("編集をやめると、ほかの操作がまた使えるようになる")
    func endEditingRestoresActions() {
        model.startEditing()
        model.endEditing()
        #expect(!model.isEditing)
        #expect(model.canExport)
        #expect(model.shareURL != nil)
        model.next()
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("編集中に別の画像を開くと、編集はやめる")
    func openingAnotherImageEndsEditing() {
        model.startEditing()
        model.open(url: folder.file("c.png"))
        #expect(!model.isEditing)
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }
}
