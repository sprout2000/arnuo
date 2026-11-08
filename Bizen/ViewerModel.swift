import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class ViewerModel: ObservableObject {
    static let shared = ViewerModel()

    static let supportedExtensions: Set<String> = [
        "gif", "jpg", "jpeg", "png", "svg", "ico", "webp", "heic", "tif", "tiff"
    ]
    static let supportedTypes: [UTType] = [.gif, .jpeg, .png, .svg, .ico, .webP, .heic, .tiff]

    @Published private(set) var files: [URL] = []
    @Published private(set) var index: Int?
    @Published var showGrid = false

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
        alert.messageText = "This file can’t be opened"
        alert.informativeText = "“\(url.lastPathComponent)” is not a supported format.\nSupported formats: GIF, JPEG, PNG, SVG, ICO, WebP, HEIC, TIFF"
        alert.runModal()
    }

    // MARK: - 移動・選択

    func next() { step(1) }
    func previous() { step(-1) }

    private func step(_ delta: Int) {
        guard files.count > 1, let current = index else { return }
        index = (current + delta + files.count) % files.count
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

    /// 再生中の NSSound を保持しておく（解放されると途中で止まる）
    private var trashSound: NSSound?

    private static let trashSoundPaths = [
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif",
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/drag to trash.aif"
    ]

    private func playTrashSound() {
        for path in Self.trashSoundPaths where FileManager.default.fileExists(atPath: path) {
            if let sound = NSSound(contentsOfFile: path, byReference: true) {
                trashSound = sound
                sound.play()
                return
            }
        }
    }

    func moveToTrash() {
        guard let current = index, let url = currentURL else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        playTrashSound()
        files.remove(at: current)
        if files.isEmpty {
            index = nil
            showGrid = false
        } else {
            index = min(current, files.count - 1)
        }
    }

    // MARK: - ズーム（キャンバスへ委譲）

    func zoomIn() { guard !showGrid else { return }; canvas?.zoom(by: 1.25) }
    func zoomOut() { guard !showGrid else { return }; canvas?.zoom(by: 1 / 1.25) }
    func resetZoom() { guard !showGrid else { return }; canvas?.resetZoom() }

    /// 矢印キーによるパン。表示ビューへの操作なので、グリッド表示中は何もしない
    @discardableResult
    private func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard !showGrid, let canvas else { return false }
        canvas.pan(dx: dx, dy: dy)
        return true
    }

    // MARK: - 外観（システム設定に依存しないライト／ダーク切り替え）

    enum AppearanceChoice: String { case light, dark }
    private static let appearanceKey = "appearance"

    /// 保存済みの設定を適用する。未設定（nil）ならシステムに従う
    func applyStoredAppearance() {
        switch UserDefaults.standard.string(forKey: Self.appearanceKey) {
        case AppearanceChoice.light.rawValue: NSApp.appearance = NSAppearance(named: .aqua)
        case AppearanceChoice.dark.rawValue: NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    /// nil を渡すとシステム設定に戻す
    func setAppearance(_ choice: AppearanceChoice?) {
        if let choice {
            UserDefaults.standard.set(choice.rawValue, forKey: Self.appearanceKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.appearanceKey)
        }
        applyStoredAppearance()
    }

    /// 現在の見た目の反対側へ切り替える
    func toggleAppearance() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        setAppearance(isDark ? .light : .dark)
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
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }

        // 矢印キー: ビューポートが動く向きにスクロール（→ なら右側が見える = 画像は左へ）
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 200 : 60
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
        case "+", "=": zoomIn()
        case "-": zoomOut()
        case "0": resetZoom()
        default: return false
        }
        return true
    }
}
