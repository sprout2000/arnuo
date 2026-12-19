import AppKit
import SwiftUI
import Testing
@testable import Arnuo

/// Edit > Undo and Redo while editing: the last markup stroke, not Undo of Move to Trash
@MainActor
@Suite("Markup Undo")
struct MarkupUndoTests {
    private static let undo = Selector(("undo:"))
    private static let redo = Selector(("redo:"))

    private final class Item: NSObject, NSValidatedUserInterfaceItem {
        let action: Selector?
        let tag = 0
        init(_ action: Selector) { self.action = action }
    }

    @Test("Outside editing, Undo and Redo go on to the window; while editing, Undo removes the last stroke and Redo is off")
    func undoRemovesStrokeWhileEditing() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let responder = MarkupUndoResponder(model: model)
        #expect(!responder.responds(to: Self.undo))
        #expect(!responder.responds(to: Self.redo))

        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        model.editSession = session
        #expect(responder.responds(to: Self.undo))
        #expect(responder.responds(to: Self.redo))
        #expect(!responder.validateUserInterfaceItem(Item(Self.undo)))   // No stroke yet
        #expect(!responder.validateUserInterfaceItem(Item(Self.redo)))

        let stroke = MarkupStroke(tool: .pen, color: RGBColor(red: 1, green: 0, blue: 0), width: 0.01,
                                  points: [CGPoint(x: 0.5, y: 0.5)])
        session.settings.strokes = [stroke, stroke]
        #expect(responder.validateUserInterfaceItem(Item(Self.undo)))
        responder.undo(nil)
        #expect(session.settings.strokes.count == 1)

        model.editSession = nil
        #expect(!responder.responds(to: Self.undo))
    }

    @Test("In the window, Undo while editing reaches the markup, not the window's undo manager")
    func windowRoutesUndoToMarkup() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let responder = MarkupUndoResponder(model: model)
        responder.install(in: window)
        let content = try #require(window.contentView)
        #expect(content.nextResponder === responder)
        #expect(responder.nextResponder === window)
        // Something SwiftUI puts after the content view later (its hosting controller): installed again, it goes
        // after that, and only once
        let controller = NSResponder()
        controller.nextResponder = window
        content.nextResponder = controller
        responder.install(in: window)
        responder.install(in: window)
        #expect(controller.nextResponder === responder)
        #expect(responder.nextResponder === window)

        // Something on the window's undo stack, as Move to Trash would leave
        let marker = Box()
        window.undoManager?.registerUndo(withTarget: marker) { $0.undone = true }
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [MarkupStroke(tool: .pen, color: RGBColor(red: 1, green: 0, blue: 0), width: 0.01,
                                                 points: [CGPoint(x: 0.5, y: 0.5)])]
        model.editSession = session
        #expect(content.tryToPerform(Self.undo, with: nil))
        #expect(session.settings.strokes.isEmpty)
        #expect(!marker.undone)
    }

    @Test("With the window itself as first responder (nothing focused yet), Undo while editing still reaches the markup")
    func windowAsFirstResponder() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear)
        window.makeFirstResponder(nil)
        #expect(window.firstResponder === window)

        let marker = Box()
        window.undoManager?.registerUndo(withTarget: marker) { $0.undone = true }
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [MarkupStroke(tool: .pen, color: RGBColor(red: 1, green: 0, blue: 0), width: 0.01,
                                                 points: [CGPoint(x: 0.5, y: 0.5)])]
        model.editSession = session
        let responder = MarkupUndoResponder(model: model)
        responder.install(in: window)
        // Undo goes along the chain from the first responder, as the menu sends it
        let start = try #require(window.firstResponder)
        #expect(start !== window)
        #expect(start.tryToPerform(Self.undo, with: nil))
        #expect(session.settings.strokes.isEmpty)
        #expect(!marker.undone)
    }

    @Test("While the edited copy is being saved, Undo doesn't remove strokes (the editor is disabled then)")
    func noUndoWhileSaving() throws {
        let folder = try TemporaryFolder()
        let model = ViewerModel()
        model.addsToRecentDocuments = false
        let session = EditSession(url: try folder.writeImage("a.png"), quarterTurns: 0)
        session.settings.strokes = [MarkupStroke(tool: .pen, color: RGBColor(red: 1, green: 0, blue: 0), width: 0.01,
                                                 points: [CGPoint(x: 0.5, y: 0.5)])]
        model.editSession = session
        let responder = MarkupUndoResponder(model: model)
        session.isSaving = true
        #expect(!responder.validateUserInterfaceItem(Item(Self.undo)))
        responder.undo(nil)
        #expect(session.settings.strokes.count == 1)
        session.isSaving = false
        #expect(responder.validateUserInterfaceItem(Item(Self.undo)))
    }

    private final class Box { var undone = false }
}
