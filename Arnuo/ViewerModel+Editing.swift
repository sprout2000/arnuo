import Foundation

// Editing: edit the current image in the editor and save it as a copy
extension ViewerModel {
    // MARK: Editing

    /// Whether the editor is open
    var isEditing: Bool { editSession != nil }

    /// Starts editing the current image, in its on-screen rotation
    func startEditing() {
        guard canExport, let url = currentURL else { return }
        if isExifShown { exifCloseRequest += 1 }
        editSession = EditSession(url: url, quarterTurns: currentRotation)
        // The original is kept open while editing, so let it be closed when its external disk is ejected
        VolumeUnmountWatcher.shared.start()
    }

    /// Stops editing and returns to the normal view (the edits are discarded)
    func endEditing() {
        ColorPanel.shared.close()
        editSession = nil
    }

    /// Saves the edited image as a copy, choosing the name and format. Ends editing once saved (the original file isn't changed)
    func saveEditedCopy() {
        guard let session = editSession, !session.isSaving else { return }
        // Close the Colors panel for the background color when saving (so it doesn't get in the way of the save dialog)
        ColorPanel.shared.close()
        let original = session.original
        let settings = session.settings
        // If it was renamed or moved while editing, suggest the current name and folder (the original folder if it was moved to the Trash)
        let current = original.currentURL.flatMap { $0.path.contains("/.Trash/") ? nil : $0 }
        // When the background is removed, choose PNG first, which keeps transparency
        let preferred: ExportFormat? = settings.background == .remove ? .png : nil
        presentSavePanel(for: current ?? session.url, directory: current?.deletingLastPathComponent(),
                         size: nil, suffix: "-edited", preferredFormat: preferred, started: {
            // Writing a large image takes a few seconds. Disable editing so changes made meanwhile aren't lost when it closes
            session.isSaving = true
        }, export: { destination, format in
            // Read the original from its open contents, even if it was renamed or deleted while editing
            guard let source = original.readableURL() else { return false }
            defer { if source.isTemporary { try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent()) } }
            return EditRenderer.export(from: source.url, settings: settings, to: destination, format: format)
        }, completion: { [weak self, weak session] saved in
            guard let self, let session else { return }
            self.finishSavingEditedCopy(session, saved: saved)
        })
    }

    /// When saving the edited image finishes. If saved, ends that editing.
    /// If the editing that started the save was already closed and another one started, that one isn't closed
    /// (internal so tests can use it)
    func finishSavingEditedCopy(_ session: EditSession, saved: Bool) {
        session.isSaving = false
        if saved, editSession === session { endEditing() }
    }
}
