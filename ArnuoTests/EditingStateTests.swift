import AppKit
import Combine
import Testing
@testable import Arnuo

/// How other features behave while the editor is open
@MainActor
@Suite("Editing state")
struct EditingStateTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    /// Prepares a folder with three images, a.png to c.png, and opens b.png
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

    @Test("Starting to edit edits the current image in its on-screen rotation")
    func startEditingUsesCurrentImageAndRotation() {
        model.rotateRight()
        model.startEditing()
        #expect(model.isEditing)
        #expect(model.editSession?.url == model.currentURL)
        #expect(model.editSession?.settings.quarterTurns == 1)
    }

    @Test("While editing, saving, copying, sharing and moving to other images aren't available")
    func otherActionsAreDisabledWhileEditing() {
        model.startEditing()
        #expect(!model.canExport)
        #expect(model.shareURL == nil)
        #expect(!model.canGoNext)
        #expect(!model.canGoPrevious)
    }

    @Test("While editing, navigation, rotation, the slideshow and the Trash don't work")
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

    @Test("Editing doesn't start while comparing or during a slideshow")
    func cannotStartEditingWhileComparing() throws {
        let a = try #require(model.files.first { $0.lastPathComponent == "a.png" })
        model.toggleCompare(a)
        model.startEditing()
        #expect(!model.isEditing)
    }

    @Test("After editing ends, the other actions are available again")
    func endEditingRestoresActions() {
        model.startEditing()
        model.endEditing()
        #expect(!model.isEditing)
        #expect(model.canExport)
        #expect(model.shareURL != nil)
        model.next()
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("Opening another image while editing ends the editing")
    func openingAnotherImageEndsEditing() {
        model.startEditing()
        model.open(url: folder.file("c.png"))
        #expect(!model.isEditing)
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("Opening another image with edits asks first; choosing Keep Editing keeps the editing and the image")
    func openingWithEditsCanKeepEditing() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.flipHorizontally()
        var asked = false
        model.discardEditsConfirmation = { asked = true; return false }
        #expect(!model.open(url: folder.file("c.png")))
        #expect(asked)
        #expect(model.editSession === session)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("Opening another image with edits asks first; choosing Discard ends the editing and opens it")
    func openingWithEditsCanDiscard() throws {
        model.startEditing()
        try #require(model.editSession).flipHorizontally()
        var asked = false
        model.discardEditsConfirmation = { asked = true; return true }
        #expect(model.open(url: folder.file("c.png")))
        #expect(asked)
        #expect(!model.isEditing)
        #expect(model.currentURL?.lastPathComponent == "c.png")
    }

    @Test("Without edits, opening another image doesn't ask")
    func openingWithoutEditsDoesNotAsk() {
        model.startEditing()
        var asked = false
        model.discardEditsConfirmation = { asked = true; return false }
        model.open(url: folder.file("c.png"))
        #expect(!asked)
        #expect(!model.isEditing)
    }

    @Test("Quitting or closing the window with edits asks first; Keep Editing keeps it open, Discard ends the editing")
    func closingWithEditsAsks() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.flipHorizontally()
        var asked = false
        model.discardEditsConfirmation = { asked = true; return false }
        #expect(!model.endEditingBeforeClosing())
        #expect(asked)
        #expect(model.editSession === session)

        model.discardEditsConfirmation = { true }
        #expect(model.endEditingBeforeClosing())
        #expect(!model.isEditing)
    }

    @Test("Quitting or closing the window waits while the edited copy is being written (without asking)")
    func closingWhileSavingWaits() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.flipHorizontally()
        session.isSaving = true
        var asked = false
        model.discardEditsConfirmation = { asked = true; return true }
        #expect(!model.endEditingBeforeClosing())
        #expect(!asked)
        #expect(model.editSession === session)
    }

    @Test("Quitting while the edited copy is being written quits once it's saved, and not if saving fails")
    func quittingWhileSavingWaitsForSave() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.flipHorizontally()
        var answers: [Bool] = []
        model.answerTermination = { answers.append($0) }

        session.isSaving = true
        #expect(model.replyToTermination() == .terminateLater)
        model.finishSavingEditedCopy(session, saved: false)
        #expect(answers == [false])
        #expect(model.editSession === session)   // The edits are kept

        session.isSaving = true
        #expect(model.replyToTermination() == .terminateLater)
        model.finishSavingEditedCopy(session, saved: true)
        #expect(answers == [false, true])
        #expect(!model.isEditing)

        // A later save doesn't answer again
        model.startEditing()
        let next = try #require(model.editSession)
        next.isSaving = true
        model.finishSavingEditedCopy(next, saved: true)
        #expect(answers == [false, true])
    }

    @Test("Quitting while Save As writes quits once every file is written, and not if one fails")
    func quittingWaitsForSaveAs() async throws {
        var answers: [Bool] = []
        model.answerTermination = { answers.append($0) }
        var failed: [String] = []
        let first = DispatchSemaphore(value: 0)
        let second = DispatchSemaphore(value: 0)
        let source = folder.file("b.png")

        // Two files being written: quitting waits for both
        model.write(to: folder.file("x.png"), format: .png, from: source, savedTurns: nil,
                    export: { _, _ in first.wait(); return true }, completion: nil)
        model.write(to: folder.file("y.png"), format: .png, from: source, savedTurns: nil,
                    export: { _, _ in second.wait(); return true }, completion: nil)
        #expect(model.savesInProgress == 2)
        #expect(model.replyToTermination() == .terminateLater)
        first.signal()
        try await waitUntil { model.savesInProgress == 1 }
        #expect(answers.isEmpty)
        second.signal()
        try await waitUntil { !answers.isEmpty }
        #expect(answers == [true])
        #expect(model.savesInProgress == 0)

        // A failed one cancels quitting and is reported
        let third = DispatchSemaphore(value: 0)
        model.write(to: folder.file("z.png"), format: .png, from: source, savedTurns: nil,
                    export: { _, _ in third.wait(); return false }, completion: nil,
                    failureAlert: { failed.append($0.lastPathComponent) })
        #expect(model.replyToTermination() == .terminateLater)
        third.signal()
        try await waitUntil { answers.count == 2 }
        #expect(answers == [true, false])
        #expect(failed == ["z.png"])

        // Without anything being written, quitting doesn't wait
        #expect(model.replyToTermination() == .terminateNow)
    }

    @Test("While Save As writes, the window isn't closed (closing it quits, which would leave no window if writing failed)")
    func closingWaitsForSaveAs() async throws {
        let done = DispatchSemaphore(value: 0)
        model.write(to: folder.file("x.png"), format: .png, from: folder.file("b.png"), savedTurns: nil,
                    export: { _, _ in done.wait(); return true }, completion: nil)
        #expect(!model.endEditingBeforeClosing())
        done.signal()
        try await waitUntil { model.savesInProgress == 0 }
        #expect(model.endEditingBeforeClosing())
    }

    @Test("Quitting while Save As writes asks about edits made meanwhile once it's written")
    func quittingAfterSaveAsAsksAboutEdits() async throws {
        var answers: [Bool] = []
        model.answerTermination = { answers.append($0) }
        let done = DispatchSemaphore(value: 0)
        model.write(to: folder.file("x.png"), format: .png, from: folder.file("b.png"), savedTurns: nil,
                    export: { _, _ in done.wait(); return true }, completion: nil)
        model.startEditing()
        let session = try #require(model.editSession)
        session.flipHorizontally()
        #expect(model.replyToTermination() == .terminateLater)
        var asked = false
        model.discardEditsConfirmation = { asked = true; return false }
        done.signal()
        try await waitUntil { !answers.isEmpty }
        #expect(asked)
        #expect(answers == [false])   // Keep Editing
        #expect(model.editSession === session)
    }

    /// Waits until the condition holds (up to 3 seconds)
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test("While the edited copy is being written, opening another image does nothing (the save isn't lost)")
    func openingWhileSavingDoesNothing() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        var asked = false
        model.discardEditsConfirmation = { asked = true; return true }
        #expect(!model.open(url: folder.file("c.png")))
        #expect(!asked)
        #expect(model.editSession === session)
        #expect(model.currentURL?.lastPathComponent == "b.png")
    }

    @Test("A stroke whose drag didn't end is flipped with the image")
    func unfinishedStrokeFlipsWithImage() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.markupTool = .pen
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.3))
        session.flipHorizontally()
        #expect(session.currentStroke == nil)
        let point = try #require(session.settings.strokes.first?.points.first)
        #expect(abs(point.x - 0.8) < 0.0001)
        #expect(abs(point.y - 0.3) < 0.0001)
    }

    @Test("Without editing, or without edits, quitting and closing don't ask")
    func closingWithoutEditsDoesNotAsk() {
        var asked = false
        model.discardEditsConfirmation = { asked = true; return false }
        #expect(model.endEditingBeforeClosing())
        model.startEditing()
        #expect(model.endEditingBeforeClosing())
        #expect(!asked)
        #expect(!model.isEditing)
    }

    @Test("A stroke whose drag didn't end counts as an edit; undo removes it, and Reset and Clear drop it")
    func unfinishedStrokeCountsAsEdit() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.markupTool = .pen
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.drawMarkup(at: CGPoint(x: 0.4, y: 0.4))
        #expect(session.hasChanges)

        session.undoStroke()
        #expect(session.currentStroke == nil)
        #expect(session.settings.strokes.isEmpty)
        #expect(!session.hasChanges)

        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.clearMarkup()
        #expect(session.currentStroke == nil)
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.reset()
        #expect(session.currentStroke == nil)
        #expect(!session.hasChanges)
    }

    @Test("Flipping and rotating change the edits at once (the preview never sees only some of them changed)")
    func flipAndRotateChangeSettingsAtOnce() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.drawMarkup(at: CGPoint(x: 0.2, y: 0.2))
        session.endMarkup()
        session.setStraighten(5)
        var changes = 0
        let observer = session.$settings.dropFirst().sink { _ in changes += 1 }
        defer { observer.cancel() }
        session.flipHorizontally()
        #expect(changes == 1)
        session.flipVertically()
        #expect(changes == 2)
        session.rotate(by: 1)
        #expect(changes == 3)
        session.setStraighten(-3)
        #expect(changes == 4)
    }

    // MARK: - Saving the edited image

    @Test("Once saved, that editing ends")
    func finishingSaveEndsThatSession() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        model.finishSavingEditedCopy(session, saved: true)
        #expect(!session.isSaving)
        #expect(!model.isEditing)
    }

    @Test("If saving fails, editing can continue")
    func failedSaveKeepsEditing() throws {
        model.startEditing()
        let session = try #require(model.editSession)
        session.isSaving = true
        model.finishSavingEditedCopy(session, saved: false)
        #expect(!session.isSaving)
        #expect(model.editSession === session)
    }

    @Test("If another editing started during the save, it isn't closed when the save finishes")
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

    @Test("The edited copy is saved next to the original, or in Pictures when it was opened from the Trash")
    func editedCopyDirectory() {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        let photos = URL(fileURLWithPath: "/Users/someone/Photos/a.jpg")
        let trashed = URL(fileURLWithPath: "/Users/someone/.Trash/a.jpg")
        let moved = URL(fileURLWithPath: "/Users/someone/Other/b.jpg")

        #expect(ViewerModel.editedCopyDirectory(current: photos, opened: photos) == photos.deletingLastPathComponent())
        #expect(ViewerModel.editedCopyDirectory(current: moved, opened: photos) == moved.deletingLastPathComponent())
        // Moved to the Trash while editing: the folder it was opened from
        #expect(ViewerModel.editedCopyDirectory(current: nil, opened: photos) == photos.deletingLastPathComponent())
        // Opened from the Trash
        #expect(ViewerModel.editedCopyDirectory(current: nil, opened: trashed) == pictures)
    }
}
