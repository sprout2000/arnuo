import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ViewerModel: ObservableObject {
    static let shared = ViewerModel()

    static let supportedExtensions: Set<String> = [
        "gif", "jpg", "jpeg", "png", "svg", "ico", "webp", "heic", "tif", "tiff", "bmp"
    ]
    static let supportedTypes: [UTType] = [.gif, .jpeg, .png, .svg, .ico, .webP, .heic, .tiff, .bmp]

    @Published private(set) var files: [URL] = []
    @Published private(set) var index: Int?
    @Published var showGrid = false
    /// 右下にポップアップ表示する縮尺（%）。nil なら非表示
    @Published private(set) var scalePopup: Int?
    private var scaleHideWork: DispatchWorkItem?
    /// 画像ごとの表示上の回転（90° 単位）。ファイルそのものは変更しない
    @Published private var rotations: [URL: Int] = [:]

    /// 現在表示中のキャンバス（ズーム操作用）
    weak var canvas: CanvasView?
    private var keyMonitor: Any?

    var currentURL: URL? {
        guard let index, files.indices.contains(index) else { return nil }
        return files[index]
    }

    // MARK: - 開く

    func isSupported(_ url: URL) -> Bool {
        guard url.isFileURL,
              Self.supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    @discardableResult
    func open(url: URL) -> Bool {
        let url = url.standardizedFileURL
        guard isSupported(url) else {
            showUnsupportedAlert(for: url)
            return false
        }
        let name = url.lastPathComponent
        var list = Self.imageFiles(in: url.deletingLastPathComponent())
        var i = list.firstIndex { $0.lastPathComponent == name }
        if i == nil {
            // サンドボックス等でフォルダを列挙できない場合は単独で表示
            list.append(url)
            i = list.count - 1
        }
        files = list
        index = i
        showGrid = false
        // Dock アイコンの右クリックメニューに「最近開いたファイル」として並ぶ
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        return true
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.supportedTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    private static func imageFiles(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
        return urls
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func showUnsupportedAlert(for url: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "This file can’t be opened")
        alert.informativeText = String(localized: "“\(url.lastPathComponent)” is not a supported format.")
            + "\n" + String(localized: "Supported formats: GIF, JPEG, PNG, SVG, ICO, WebP, HEIC, TIFF, BMP")
        alert.runModal()
    }

    // MARK: - 移動・選択

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard let current = index else { return }
        if files.count > 1 {
            index = (current + delta + files.count) % files.count
        }
        // グリッド表示中に「次へ」「前へ」が選ばれたら、その画像の表示へ遷移する
        if showGrid { showGrid = false }
    }

    func select(_ i: Int) {
        guard files.indices.contains(i) else { return }
        index = i
        showGrid = false
    }

    func toggleGrid() {
        guard !files.isEmpty else { return }
        showGrid.toggle()
    }

    // MARK: - ゴミ箱

    func moveToTrash() {
        guard let current = index, let url = currentURL else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        rotations[url] = nil
        files.remove(at: current)
        if files.isEmpty {
            index = nil
            showGrid = false
        } else {
            index = min(current, files.count - 1)
        }
    }

    // MARK: - 回転（表示のみ）

    var currentRotation: Int {
        guard let url = currentURL else { return 0 }
        return rotations[url] ?? 0
    }

    func rotateLeft() { rotate(by: -1) }
    func rotateRight() { rotate(by: 1) }

    private func rotate(by delta: Int) {
        guard let url = currentURL, !showGrid else { return }
        rotations[url] = (((rotations[url] ?? 0) + delta) % 4 + 4) % 4
    }

    // MARK: - 縮尺ポップアップ

    func showScale(_ percent: Int) {
        // SwiftUI のビュー更新中に呼ばれることがあるので、次のループで反映する
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scalePopup = percent
            self.scaleHideWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.scalePopup = nil }
            self.scaleHideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
        }
    }

    // MARK: - ズーム（キャンバスへ委譲）

    /// キーボード／ボタンでの 1 回あたりの倍率
    private static let zoomStep: CGFloat = 1.15
    func zoomIn() { guard !showGrid else { return }; canvas?.zoom(by: Self.zoomStep) }
    func zoomOut() { guard !showGrid else { return }; canvas?.zoom(by: 1 / Self.zoomStep) }
    func resetZoom() { guard !showGrid else { return }; canvas?.resetZoom() }
    func actualSize() { guard !showGrid else { return }; canvas?.actualSize() }

    /// 矢印キーによるパン。表示ビューへの操作なので、グリッド表示中は何もしない
    @discardableResult
    private func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard !showGrid, let canvas else { return false }
        canvas.pan(dx: dx, dy: dy)
        return true
    }

    // MARK: - キーボード

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        // 開くダイアログや文字入力中は無視
        guard let window = event.window,
              !(window is NSPanel),
              !(window.firstResponder is NSText) else { return false }
        // ⌘← / ⌘→: 前・次の画像へ移動（J / K と同じ）
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.keyCode {
            case 123: previous(); return true   // ←
            case 124: next(); return true       // →
            default: return false
            }
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }

        // 矢印キー: ビューポートが動く向きにスクロール（→ なら右側が見える = 画像は左へ）
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 80 : 20
        switch event.keyCode {
        case 123: return pan(dx: step, dy: 0)    // ←
        case 124: return pan(dx: -step, dy: 0)   // →
        case 125: return pan(dx: 0, dy: -step)   // ↓
        case 126: return pan(dx: 0, dy: step)    // ↑
        default: break
        }

        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }

        switch key {
        case "j": next()
        case "k": previous()
        case "h": toggleGrid()
        case "+", "=", "i": zoomIn()
        case "-", "o": zoomOut()
        case "0": resetZoom()
        default: return false
        }
        return true
    }
}
