import AppKit

// キーボード: 画像のウィンドウでのキー操作
extension ViewerModel {
    // MARK: - キーボード

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }


    private func handle(_ event: NSEvent) -> Bool {
        // Exif のポップオーバーを開いている間は、Esc でポップオーバーだけを閉じる
        // （フルスクリーンやスライドショーは終わらせない）。画像の切り替えや拡大・縮小のキーは効かないようにする
        // （ポップオーバーの後ろで画像が変わり、中身だけが別の画像の情報になるのを防ぐ）
        if isExifShown, let window = event.window,
           window === viewerWindow || window.className.contains("Popover") {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            if event.keyCode == 53, modifiers.isEmpty {
                exifCloseRequest += 1
                return true
            }
            let isCommandArrow = modifiers == .command && (event.keyCode == 123 || event.keyCode == 124)
            return modifiers.isEmpty || isCommandArrow
        }
        // 開くダイアログや文字入力中は無視
        // 「設定」パネルなど、画像のウィンドウ以外では無視
        guard let window = event.window,
              viewerWindow == nil || window === viewerWindow,
              !(window is NSPanel),
              !(window.firstResponder is NSText) else { return false }
        return handleKey(KeyPress(event), in: window)
    }

    /// 押されたキー（テストからも作れるように、NSEvent から必要なものだけを取り出す）
    struct KeyPress {
        var keyCode: UInt16
        /// 修飾キーを除いた文字（「C」のキーなら "c"）
        var characters: String?
        var modifierFlags: NSEvent.ModifierFlags = []
        var isARepeat = false

        init(keyCode: UInt16, characters: String? = nil, modifierFlags: NSEvent.ModifierFlags = [],
             isARepeat: Bool = false) {
            self.keyCode = keyCode
            self.characters = characters
            self.modifierFlags = modifierFlags
            self.isARepeat = isARepeat
        }

        @MainActor
        init(_ event: NSEvent) {
            self.init(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                      modifierFlags: event.modifierFlags, isARepeat: event.isARepeat)
        }

        /// ショートカットとして見るキー（小文字）。英字や数字・記号が来ればそれを使い、
        /// アラビア語・ヒンディー語・ロシア語などのキー配置で英字以外が来たときは、キーの位置で判断する
        var shortcutKey: String? {
            if let characters, !characters.isEmpty, characters.allSatisfy(\.isASCII) {
                return characters.lowercased()
            }
            return Self.keysByPosition[keyCode]
        }

        /// キーの位置（キーコード）と、英字の配列（US）でのキー
        static let keysByPosition: [UInt16: String] = [
            8: "c", 38: "j", 40: "k", 4: "h", 5: "g", 34: "i", 31: "o", 29: "0", 18: "1", 24: "=", 27: "-"
        ]
    }

    /// 画像のウィンドウで押されたキーを処理する。処理したら true（ほかには渡さない）
    /// - Parameter window: キーが押されたウィンドウ（Esc でフルスクリーンを終えるのに使う）
    func handleKey(_ event: KeyPress, in window: NSWindow?) -> Bool {
        isNavigationKeyRepeat = event.isARepeat
        defer { isNavigationKeyRepeat = false }
        // 編集中は、キー操作を編集画面に任せる（Esc は「キャンセル」）
        if isEditing { return false }
        // ⌘Delete（ゴミ箱に移動）を押し続けたときのキーリピートは無視する。
        // 押し続けても画像が次々にゴミ箱へ移らず、押すたびに 1 枚だけ移るようにする
        // （ここで止めると、メニューのキーボードショートカットにも届かない）
        if event.keyCode == 51, event.isARepeat,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            return true
        }
        // ⌃G（サムネイル一覧の表示・非表示）を押し続けたときのキーリピートも、同じように止める
        // （一覧が出たり消えたりを繰り返さないように）
        if event.isARepeat, event.shortcutKey == "g",
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .control {
            return true
        }
        // ⌘← / ⌘→: 前・次の画像へ移動（J / K と同じ）。
        // 右から左に書く言語（アラビア語など）では、画面の並びに合わせて ← が次、→ が前
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            // ⌘C: 表示中の画像をコピー（キーボードの配列に関係なく「C」のキーで）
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
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }

        // Esc: 比較する画像を選んでいたら、選択を外す（フルスクリーンは、次の Esc で終える）
        if event.keyCode == 53, !compareSelection.isEmpty {
            endComparison()
            return true
        }

        // Esc: スライドショーを止め、フルスクリーンなら元の画面に戻る
        if event.keyCode == 53 {
            let isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
            guard isSlideshowRunning || isFullScreen else { return false }
            stopSlideshow()
            if isFullScreen { window?.toggleFullScreen(nil) }
            return true
        }

        // ← / →: 「ウィンドウに合わせて表示」しているときはパンできないので、前・次の画像へ切り替える
        // （拡大しているときは、これまでどおりパン。スライドショー中は previous / next の中で無視される）
        // （右から左に書く言語では、画面の並びに合わせて ← が次、→ が前）
        // （比較表示中は前後に移動しないので、何もしない）
        if event.keyCode == 123 || event.keyCode == 124, canvas?.isFittedToWindow ?? true {
            if !isComparing {
                (event.keyCode == 123) != isRightToLeft ? previous() : next()
            }
            return true
        }

        // 矢印キー: ビューポートが動く向きにスクロール（→ なら右側が見える = 画像は左へ）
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
            // 押し続けたときのキーリピートでは切り替えない（一覧が出たり消えたりを繰り返さないように）。
            // キーは受け取ったことにして、ほかには渡さない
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
