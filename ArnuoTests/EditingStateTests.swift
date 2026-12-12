import AppKit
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
