import AppKit

/// Takes Edit > Undo (⌘Z) and Redo (⇧⌘Z) while editing, so Undo removes the last markup stroke (as the editor's Undo
/// button does) instead of reaching the window's undo manager, where it would put an image back from the Trash with
/// nothing shown. Outside editing it doesn't answer them, and they go on to the window as before.
///
/// It sits right before the window in the responder chain (after the content view and SwiftUI's hosting controller),
/// so a text field being edited (its field editor comes earlier) still undoes its typing
final class MarkupUndoResponder: NSResponder, NSUserInterfaceValidations {
    private static let undo = Selector(("undo:"))
    private static let redo = Selector(("redo:"))

    private weak var model: ViewerModel?

    init(model: ViewerModel) {
        self.model = model
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    /// Puts it into the window's responder chain, right before the window. Called when editing starts: SwiftUI sets
    /// up the chain after the window appears (putting its hosting controller after the content view), so a place
    /// taken earlier is lost. The caller keeps it: a responder doesn't keep the next one
    func install(in window: NSWindow) {
        guard let content = window.contentView else { return }
        // Undo and Redo start at the first responder: if that's the window itself (nothing in it took focus yet),
        // they'd reach the window before this. The content view takes focus then, so they pass here first
        if window.firstResponder === window { window.makeFirstResponder(content) }
        var last: NSResponder = content
        while let next = last.nextResponder, next !== window {
            if next === self { return }   // Already there
            last = next
        }
        nextResponder = last.nextResponder
        last.nextResponder = self
    }

    private var session: EditSession? { model?.editSession }
    /// The session while its edits can be changed: not while the edited copy is being saved (the editor is
    /// disabled then)
    private var editableSession: EditSession? { session.flatMap { $0.isSaving ? nil : $0 } }

    /// Answers Undo and Redo only while editing
    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == Self.undo || aSelector == Self.redo { return session != nil }
        return super.responds(to: aSelector)
    }

    @objc func undo(_ sender: Any?) {
        guard let session = editableSession else { return }
        session.undoStroke()
    }

    /// Markup has no Redo: nothing to do (and the menu item is disabled)
    @objc func redo(_ sender: Any?) {}

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let session = editableSession else { return false }
        switch item.action {
        case Self.undo:
            // A stroke whose drag didn't end counts too, as for the editor's Undo button
            return !session.settings.strokes.isEmpty || session.currentStroke != nil
        default:
            return false
        }
    }
}
