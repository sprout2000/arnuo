import AppKit
import Testing
@testable import Arnuo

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

    // MARK: - 編集した画像の保存

    @Test("保存できたら、その編集を終える")
    func finishingSaveEndsThatSession() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        model.finishSavingEditedCopy(session, saved: true)
        #expect(!session.isSaving)
        #expect(!model.isEditing)
    }

    @Test("保存できなかったら、編集を続けられる")
    func failedSaveKeepsEditing() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        model.finishSavingEditedCopy(session, saved: false)
        #expect(!session.isSaving)
        #expect(model.editSession === session)
    }

    @Test("保存中に別の編集を始めていたら、保存が終わってもそちらは閉じない")
    func finishingSaveKeepsNewerSession() throws {
        model.startEditing()
        let old = try #require(model.editSession)
        old.isSaving = true
        model.endEditing()
        model.startEditing()
        let newer = try #require(model.editSession)
        model.finishSavingEditedCopy(old, saved: true)
        #expect(model.editSession === newer)
    }

    @Test("編集していないときや、編集で何も変えていないときは、尋ねずに終了する")
    func terminatesWithoutChanges() {
        #expect(model.replyToTermination() == .terminateNow)
        model.startEditing()
        #expect(model.replyToTermination() == .terminateNow)
    }

    @Test("保存している間は、終了しない")
    func doesNotTerminateWhileSaving() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        #expect(model.replyToTermination() == .terminateCancel)
    }

    @Test("編集していないときや、編集で何も変えていないときは、尋ねずにウィンドウを閉じる。保存している間は閉じない")
    func closingWindow() throws {
        let window = NSWindow()
        #expect(model.confirmClosingWindow(window))
        model.startEditing()
        #expect(model.confirmClosingWindow(window))
        let session = try #require(model.editSession)
        session.isSaving = true
        #expect(!model.confirmClosingWindow(window))
    }
}
