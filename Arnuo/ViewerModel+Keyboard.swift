import AppKit

// Keyboard: key handling in the image window
extension ViewerModel {
    // MARK: - Keyboard

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }


    private func handle(_ event: NSEvent) -> Bool {
        // While the Exif popover is open, Esc closes only the popover
        // (it doesn't end full screen or the slideshow). The other keys work as usual, such as switching images
        // and zooming (switching images closes the popover)
        if isExifShown, let window = event.window,
           window === viewerWindow || window.className.contains("Popover") {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            if event.keyCode == 53, modifiers.isEmpty {
                closeExif()
                return true
            }
            let press = KeyPress(event)
            // In the popover, ⌘C copies the selected values (not the image)
            if window !== viewerWindow, modifiers == .command, press.shortcutKey == "c" { return false }
            return handleKey(press, in: viewerWindow)
        }
        // Ignore while an open dialog or text input is active
        // Ignore outside the image window, such as the Settings panel
        guard let window = event.window,
              viewerWindow == nil || window === viewerWindow,
              !(window is NSPanel),
              !(window.firstResponder is NSText) else { return false }
        return handleKey(KeyPress(event), in: window)
    }

    /// A pressed key (only what's needed is taken from NSEvent, so tests can make one too)
    struct KeyPress {
        var keyCode: UInt16
        /// The characters without modifiers ("c" for the C key)
        var characters: String?
        var modifierFlags: NSEvent.ModifierFlags = []
        var isARepeat = false

        /// The key to use for shortcuts (lowercase). Uses the character if it's a letter, digit or symbol;
        /// with layouts that produce other characters, such as Arabic, Hindi or Russian, decides by the key's position.
        /// The 0 and 1 keys of the number row always go by position: some layouts type a symbol there
        /// without Shift (French: à and &, Czech: é and +), which would make 0 work and 1 not, or 1 zoom in
        var shortcutKey: String? {
            if Self.numberRowKeys.contains(keyCode) { return Self.keysByPosition[keyCode] }
            if let characters, !characters.isEmpty, characters.allSatisfy(\.isASCII) {
                return characters.lowercased()
            }
            return Self.keysByPosition[keyCode]
        }

        /// The key codes of the 0 and 1 keys in the number row (not the keypad)
        static let numberRowKeys: Set<UInt16> = [29, 18]

        /// Key positions (key codes) and their keys on the US layout
        static let keysByPosition: [UInt16: String] = [
            8: "c", 38: "j", 40: "k", 4: "h", 5: "g", 34: "i", 31: "o", 29: "0", 18: "1", 24: "=", 27: "-"
        ]
    }

    /// Handles a key pressed in the image window. Returns true if handled (it isn't passed on)
    /// - Parameter window: The window where the key was pressed (used to leave full screen with Esc)
    func handleKey(_ event: KeyPress, in window: NSWindow?) -> Bool {
        isNavigationKeyRepeat = event.isARepeat
        defer { isNavigationKeyRepeat = false }
        // While editing, leave key handling to the editor (Esc is Cancel)
        if isEditing { return false }
        // Ignore key repeats of Esc: each Esc ends one thing (the comparison, the Exif popover, the editor, then
        // full screen), so holding it a little too long doesn't also leave full screen
        if event.keyCode == 53, event.isARepeat { return true }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Ignore key repeats of ⌘Delete (Move to Trash) when held down,
        // so holding it doesn't move one image after another to the Trash; each press moves only one
        // (stopping it here also keeps it from reaching the menu's keyboard shortcut)
        if event.keyCode == 51, event.isARepeat, modifiers == .command {
            return true
        }
        // Stop key repeats of ⌃G (show or hide the thumbnail strip) the same way
        // (so the strip doesn't keep appearing and disappearing)
        if event.isARepeat, event.shortcutKey == "g", modifiers == .control {
            return true
        }
        // ⌘← / ⌘→: previous or next image (same as J / K).
        // In right-to-left languages (such as Arabic), ← is next and → is previous, following the screen layout
        if modifiers == .command {
            // ⌘C: copy the current image (with the C key, whatever the keyboard layout)
            if event.shortcutKey == "c" {
                guard canExport else { return false }
                copyCurrentImage()
                return true
            }
            switch event.keyCode {
            case 123: isRightToLeft ? next() : previous(); return true   // ←
            case 124: isRightToLeft ? previous() : next(); return true   // →
            default: return false
            }
        }
        guard modifiers.subtracting(.shift).isEmpty else { return false }

        // Esc: if images are checked for comparison, uncheck them (full screen ends with the next Esc)
        if event.keyCode == 53, !compareSelection.isEmpty {
            endComparison()
            return true
        }

        // Esc: stop the slideshow, and leave full screen
        if event.keyCode == 53 {
            let isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
            guard isSlideshowRunning || isSlideshowStarting || isFullScreen else { return false }
            stopSlideshow(exitsFullScreen: false)
            if isFullScreen { window?.toggleFullScreen(nil) }
            return true
        }

        // Home / End: the first or last image (fn-← / fn-→ on keyboards without these keys).
        // They go by the list's order, not the screen, so they aren't swapped in right-to-left languages,
        // and they work whether or not the image is zoomed in
        switch event.keyCode {
        case 115: first(); return true   // Home
        case 119: last(); return true    // End
        default: break
        }

        // ← / →: when fitted to the window there's nothing to pan, so switch to the previous or next image
        // (when zoomed in, pan as before; during a slideshow, previous / next ignore it)
        // (in right-to-left languages, ← is next and → is previous, following the screen layout)
        // (while comparing, there's no previous or next, so do nothing)
        // (also while Fit to Window's animation runs: panning would stop it halfway)
        if event.keyCode == 123 || event.keyCode == 124, canvas?.isFittedOrReturningToFit ?? true {
            if !isComparing {
                (event.keyCode == 123) != isRightToLeft ? previous() : next()
            }
            return true
        }

        // Arrow keys: scroll in the direction the viewport moves (→ shows the right side, so the image moves left)
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 80 : 20
        switch event.keyCode {
        case 123: return pan(dx: step, dy: 0)    // ←
        case 124: return pan(dx: -step, dy: 0)   // →
        case 125: return pan(dx: 0, dy: -step)   // ↓
        case 126: return pan(dx: 0, dy: step)    // ↑
        default: break
        }

        guard let key = event.shortcutKey else { return false }

        switch key {
        case "j": next()
        case "k": previous()
        case "h":
            // Don't toggle on key repeats when held down (so the strip doesn't keep appearing and disappearing).
            // Treat the key as handled and don't pass it on
            if !event.isARepeat { toggleThumbnails() }
        case "+", "=", "i": zoomIn()
        case "-", "o": zoomOut()
        case "0": resetZoom()
        case "1": actualSize()
        default: return false
        }
        return true
    }
}

extension ViewerModel.KeyPress {
    /// (In an extension, so the struct keeps its memberwise initializer, which tests use)
    @MainActor
    init(_ event: NSEvent) {
        self.init(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                  modifierFlags: event.modifierFlags, isARepeat: event.isARepeat)
    }
}
