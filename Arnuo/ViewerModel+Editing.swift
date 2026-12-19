import AppKit

// Editing: edit the current image in the editor and save it as a copy
extension ViewerModel {
    // MARK: Editing

    /// Whether the editor is open
    var isEditing: Bool { editSession != nil }

    /// Starts editing the current image, in its on-screen rotation
    func startEditing() {
        guard canExport, !isSheetShown, let url = currentURL else { return }
        closeExif()
        editSession = EditSession(url: url, quarterTurns: currentRotation)
        // ⌘Z removes the last markup stroke, not Undo of Move to Trash
        if let viewerWindow { markupUndoResponder.install(in: viewerWindow) }
        // The original is kept open while editing, so let it be closed when its external disk is ejected
        VolumeUnmountWatcher.shared.start()
    }

    /// Stops editing and returns to the normal view (the edits are discarded)
    /// - Parameter checksImage: Whether to check the shown image now (false when another image is about to be opened)
    func endEditing(checksImage: Bool = true) {
        ColorPanel.shared.close()
        guard editSession != nil else { return }
        editSession = nil
        // The image isn't checked while editing, so check it now (if it was overwritten with something unreadable
        // or deleted meanwhile, warn and remove it, as when moving to it)
        if checksImage { checkCurrentFile() }
    }

    /// Ends editing before another image is opened. If there are edits, asks first whether to discard them.
    /// - Returns: false if the user chose to keep editing (then nothing is opened)
    func endEditingBeforeOpening() -> Bool {
        guard let session = editSession else { return true }
        // Not while the edited copy is being written (ending the editing would lose the save, and quitting wouldn't wait for it)
        if session.isSaving {
            NSSound.beep()
            return false
        }
        if session.hasChanges {
            // Close the Colors panel for the background color before showing the confirmation dialog
            ColorPanel.shared.close()
            guard (discardEditsConfirmation ?? Self.askToDiscardEdits)() else { return false }
        }
        endEditing(checksImage: false)   // The image being opened is checked instead
        return true
    }

    /// When the app is asked to quit. While the edited copy or a file from Save As or Resize Image is being written,
    /// it quits once all of them finish (if one fails, it doesn't quit, so the edits aren't lost and the failure is seen).
    /// Otherwise as endEditingBeforeClosing()
    func replyToTermination() -> NSApplication.TerminateReply {
        if isWritingFiles {
            quitsAfterSaving = true
            return .terminateLater
        }
        return endEditingBeforeClosing() ? .terminateNow : .terminateCancel
    }

    /// Answers a quit postponed by replyToTermination() once a save finishes: no at once if it failed,
    /// and otherwise when nothing is being written any more, as quitting would then (internal so tests can use it)
    func answerPostponedQuit(saved: Bool) {
        guard quitsAfterSaving else { return }
        if saved {
            guard !isWritingFiles else { return }
        }
        quitsAfterSaving = false
        // Editing still open (e.g. started while Save As was writing) asks about its edits as quitting does
        let quits = saved && endEditingBeforeClosing()
        (answerTermination ?? { NSApp.reply(toApplicationShouldTerminate: $0) })(quits)
    }

    /// Before the window closes or the app quits. While editing with edits, asks whether to discard them
    /// (Keep Editing keeps everything open). While the edited copy or a file from Save As or Resize Image is being
    /// written, the window isn't closed: closing it quits, which would wait with no window, and if writing then failed
    /// the app would be left running without one
    /// - Returns: whether it can close
    func endEditingBeforeClosing() -> Bool {
        if isWritingFiles {
            NSSound.beep()
            return false
        }
        return endEditingBeforeOpening()
    }

    /// Whether a file is being written: the edited copy, or a file from Save As or Resize Image. Quitting waits for
    /// them and the window stays open meanwhile
    var isWritingFiles: Bool {
        savesInProgress > 0 || editSession?.isSaving == true
    }

    /// Close (⌘W, and the window's close button): closes the active window. The image window asks first while editing
    func closeWindow(_ window: NSWindow?) {
        guard let window else { return }
        guard window === viewerWindow else {
            // A sheet (Settings, Recognized Text and so on) is closed with its own buttons
            if window.sheetParent != nil {
                NSSound.beep()
            } else {
                window.performClose(nil)
            }
            return
        }
        // Not while a sheet (a dialog or Settings) is open on it
        guard window.attachedSheet == nil, endEditingBeforeClosing() else { return }
        window.close()
    }

    /// Asks whether to discard the edits (the same question as the editor's Cancel button). true if Discard was chosen
    private static func askToDiscardEdits() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Discard your edits?")
        alert.addButton(withTitle: String(localized: "Discard")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Keep Editing"))   // Esc also chooses it
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Saves the edited image as a copy, choosing the name and format. Ends editing once saved (the original file isn't changed)
    func saveEditedCopy() {
        guard let session = editSession, !session.isSaving, !session.isWaitingForSubject else { return }
        // Close the Colors panel for the background color when saving (so it doesn't get in the way of the save dialog)
        ColorPanel.shared.close()
        // A stroke whose drag didn't end (e.g. the window lost focus while drawing) is saved as drawn
        session.endMarkup()
        let original = session.original
        let settings = session.settingsForSaving
        let previewMask = session.previewSubjectMask
        // If it was renamed or moved while editing, suggest the current name and folder (the original folder if it was moved to the Trash)
        let current = original.currentURL.flatMap { Self.isInTrash($0) ? nil : $0 }
        // When the background is removed, choose PNG first, which keeps transparency; otherwise the original's format
        let preferred: ExportFormat = settings.background == .remove ? .png : session.originalFormat
        presentSavePanel(for: current ?? session.url,
                         directory: Self.editedCopyDirectory(current: current, opened: session.url),
                         size: nil, suffix: "-edited", preferredFormat: preferred, started: {
            // Writing a large image takes a few seconds. Disable editing so changes made meanwhile aren't lost when it closes
            session.isSaving = true
        }, export: { _, destination, format in
            // Read the original from its open contents, even if it was renamed or deleted while editing.
            // Meanwhile its disk isn't ejected, as it's read several times
            original.read { source in
                EditRenderer.export(from: source, settings: settings, to: destination, format: format,
                                    previewMask: previewMask?.cgImage)
            } ?? false
        }, completion: { [weak self, weak session] saved in
            guard let self, let session else { return }
            self.finishSavingEditedCopy(session, saved: saved)
        })
    }

    /// The folder suggested for saving the edited copy: the original's current folder; if it was moved to the Trash,
    /// the folder it was opened from; and if it was opened from the Trash, Pictures (internal so tests can use it)
    nonisolated static func editedCopyDirectory(current: URL?, opened: URL) -> URL? {
        if let current { return current.deletingLastPathComponent() }
        if isInTrash(opened) {
            return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        }
        return opened.deletingLastPathComponent()
    }

    /// When saving the edited image finishes. If saved, ends that editing.
    /// If the editing that started the save was already closed and another one started, that one isn't closed
    /// (internal so tests can use it)
    func finishSavingEditedCopy(_ session: EditSession, saved: Bool) {
        session.isSaving = false
        if saved, editSession === session { endEditing() }
        // Quitting was asked while writing: quit now if it was saved (and nothing else is being written)
        answerPostponedQuit(saved: saved)
    }
}
