import AppKit
import Testing
@testable import Arnuo

/// Key handling in the image window
@MainActor
@Suite("Key handling")
struct KeyHandlingTests {
    let folder: TemporaryFolder
    let model: ViewerModel

    // Key codes
    private let escape: UInt16 = 53
    private let left: UInt16 = 123
    private let right: UInt16 = 124
    private let delete: UInt16 = 51
    private let home: UInt16 = 115
    private let end: UInt16 = 119

    /// Prepares a folder with five images, a.png to e.png, and opens c.png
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

    /// Presses a key (for character keys, characters holds that character)
    @discardableResult
    private func press(_ keyCode: UInt16, _ characters: String? = nil,
                       _ modifiers: NSEvent.ModifierFlags = [], repeat isARepeat: Bool = false) -> Bool {
        model.handleKey(ViewerModel.KeyPress(keyCode: keyCode, characters: characters,
                                             modifierFlags: modifiers, isARepeat: isARepeat), in: nil)
    }

    // MARK: - Previous and next image

    @Test("J moves to the next image and K to the previous one")
    func jAndK() {
        #expect(press(38, "j"))
        #expect(currentName == "d.png")
        #expect(press(40, "k"))
        #expect(currentName == "c.png")
    }

    @Test("When fitted to the window, ← and → move to the previous and next image")
    func arrowsNavigateWhenFitted() {
        #expect(press(right))
        #expect(currentName == "d.png")
        #expect(press(left))
        #expect(currentName == "c.png")
    }

    @Test("⌘← and ⌘→ also move to the previous and next image")
    func commandArrowsNavigate() {
        #expect(press(right, nil, .command))
        #expect(currentName == "d.png")
        #expect(press(left, nil, .command))
        #expect(currentName == "c.png")
    }

    @Test("Home and End move to the first and last image, and are handled at either end too")
    func homeAndEnd() {
        #expect(press(home))
        #expect(currentName == "a.png")
        #expect(press(home))   // Already at the first image: handled, nothing changes
        #expect(currentName == "a.png")
        #expect(press(end))
        #expect(currentName == "e.png")
        #expect(press(end))
        #expect(currentName == "e.png")
    }

    @Test("Home and End also work when zoomed in (they don't pan)")
    func homeAndEndWhenZoomedIn() async throws {
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.source = .init(url: url("c.png"), modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        canvas.zoom(by: 3, animated: false)
        #expect(!canvas.isFittedOrReturningToFit)
        #expect(press(end))
        #expect(currentName == "e.png")
    }

    @Test("While comparing, Home and End don't move (handled, as ← and → are)")
    func homeAndEndWhileComparing() {
        model.toggleCompare(url("a.png"))
        #expect(press(home))
        #expect(press(end))
        #expect(currentName == "c.png")
        #expect(model.isComparing)
    }

    @Test("While editing, Home and End are left to the editor")
    func homeAndEndWhileEditing() {
        model.startEditing()
        #expect(!press(home))
        #expect(!press(end))
        #expect(currentName == "c.png")
    }

    @Test("Home and End with ⌘, ⌥ or ⌃ are passed on")
    func homeAndEndWithModifiersArePassedOn() {
        #expect(!press(home, nil, .command))
        #expect(!press(end, nil, .option))
        #expect(!press(end, nil, .control))
        #expect(currentName == "c.png")
    }

    @Test("H shows and hides the thumbnail strip")
    func hTogglesThumbnails() {
        let before = model.showThumbnails
        #expect(press(4, "h"))
        #expect(model.showThumbnails != before)
    }

    @Test("Key repeats from holding H don't toggle the thumbnail strip")
    func hRepeatIsIgnored() {
        let before = model.showThumbnails
        #expect(press(4, "h", repeat: true))
        #expect(model.showThumbnails == before)
    }

    @Test("Key repeats from holding ⌃G stop here (they don't reach the menu and toggle it)")
    func controlGRepeatIsIgnored() {
        let before = model.showThumbnails
        #expect(press(5, "g", .control, repeat: true))
        #expect(model.showThumbnails == before)
        // The initial press (not a repeat) is passed on to the menu's keyboard shortcut
        #expect(!press(5, "g", .control))
    }

    @Test("Key repeats from holding ⌘Delete stop here (so several images aren't moved to the Trash)")
    func commandDeleteRepeatIsIgnored() {
        #expect(press(delete, nil, .command, repeat: true))
        #expect(FileManager.default.fileExists(atPath: url("c.png").path))
    }

    @Test("Esc with nothing to do is passed on")
    func escapeWithNothingToEnd() {
        #expect(!press(escape))
    }

    @Test("Keys with other modifiers are passed on")
    func otherModifiersArePassedOn() {
        #expect(!press(38, "j", .option))
        #expect(currentName == "c.png")
    }

    @Test("With non-Latin layouts (such as Arabic), J, K and H work by key position")
    func nonLatinLayouts() {
        // Pressing the keys at the J and K positions on the Arabic layout sends non-Latin characters
        #expect(press(38, "ت"))
        #expect(currentName == "d.png")
        #expect(press(40, "ن"))
        #expect(currentName == "c.png")
        let before = model.showThumbnails
        #expect(press(4, "ا"))
        #expect(model.showThumbnails != before)
    }

    @Test("With a different Latin layout (such as Dvorak), the typed character decides")
    func latinLayoutsUseCharacters() {
        // On Dvorak, j is at the position of C on the US layout
        #expect(press(8, "j"))
        #expect(currentName == "d.png")
    }

    @Test("0 fits to the window and 1 shows actual size (1:1). Both keys are handled")
    func zoomKeys() {
        #expect(press(29, "0"))
        #expect(press(18, "1"))
        // The keypad 1 also goes by the typed character
        #expect(press(83, "1"))
        #expect(currentName == "c.png")
    }

    @Test("The key used for shortcuts")
    func shortcutKey() {
        #expect(ViewerModel.KeyPress(keyCode: 8, characters: "C").shortcutKey == "c")
        #expect(ViewerModel.KeyPress(keyCode: 8, characters: "ؤ").shortcutKey == "c")
        #expect(ViewerModel.KeyPress(keyCode: 29, characters: "٠").shortcutKey == "0")
        #expect(ViewerModel.KeyPress(keyCode: 18, characters: "١").shortcutKey == "1")
        #expect(ViewerModel.KeyPress(keyCode: 0, characters: "ش").shortcutKey == nil)
        // The number row's 0 and 1 go by position, also when the layout types a symbol there (French, Czech)
        #expect(ViewerModel.KeyPress(keyCode: 29, characters: "à").shortcutKey == "0")
        #expect(ViewerModel.KeyPress(keyCode: 18, characters: "&").shortcutKey == "1")
        #expect(ViewerModel.KeyPress(keyCode: 18, characters: "+").shortcutKey == "1")
        // The keypad's keys still go by the typed character
        #expect(ViewerModel.KeyPress(keyCode: 69, characters: "+").shortcutKey == "+")
        #expect(ViewerModel.KeyPress(keyCode: 38, characters: nil).shortcutKey == "j")
    }

    // MARK: - While comparing

    @Test("Esc while comparing ends comparing")
    func escapeEndsComparison() {
        model.toggleCompare(url("a.png"))
        #expect(model.isComparing)
        #expect(press(escape))
        #expect(!model.isComparing)
    }

    @Test("Key repeats from holding Esc don't go on past the first step (ending the comparison)")
    func escapeRepeatIsIgnored() {
        model.toggleCompare(url("a.png"))
        #expect(press(escape, repeat: true))
        #expect(model.isComparing)
        #expect(press(escape))
        #expect(!model.isComparing)
        // A repeat with nothing left to end does nothing either
        #expect(press(escape, repeat: true))
    }

    @Test("While comparing, ← → J K don't move to the previous or next image")
    func noNavigationWhileComparing() {
        model.toggleCompare(url("a.png"))
        #expect(press(right))   // The key is handled but does nothing
        press(38, "j")
        press(right, nil, .command)
        #expect(currentName == "c.png")
        #expect(model.isComparing)
    }

    @Test("⌘C while comparing doesn't copy and is passed on")
    func commandCWhileComparing() {
        model.toggleCompare(url("a.png"))
        #expect(!press(8, "c", .command))
    }

    // MARK: - While editing

    @Test("While editing, all key handling is left to the editor")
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

    @Test("Right after Fit to Window, while its animation runs, → moves to the next image instead of stopping the animation")
    func arrowDuringFitAnimationNavigates() async throws {
        let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        model.canvas = canvas
        canvas.source = .init(url: url("c.png"), modified: nil)
        for _ in 0..<250 where !canvas.hasImage {
            try await Task.sleep(for: .milliseconds(20))
        }
        canvas.zoom(by: 3, animated: false)
        canvas.resetZoom()   // Fit to Window: animates for 0.25 seconds
        #expect(!canvas.isFittedToWindow)
        #expect(canvas.isFittedOrReturningToFit)
        #expect(press(right))
        #expect(currentName == "d.png")
    }
}
