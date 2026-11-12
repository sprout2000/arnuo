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
    /// ウィンドウ下部のサムネイル一覧（横並び）を表示するか
    @Published var showThumbnails = false
    /// 画像ごとの表示上の回転（90° 単位）。ファイルそのものは変更しない
    @Published private var rotations: [URL: Int] = [:]
    /// スライドショーの実行中か
    @Published private(set) var isSlideshowRunning = false
    private var slideshowTimer: Timer?
    /// スライドショーで次の画像へ進むまでの秒数
    private static let slideshowInterval: TimeInterval = 3

    /// 現在の縮尺（1 = 100%）と、その最小（フィット）・最大値。下部のズームスライダーが使う
    @Published private(set) var zoomScale: CGFloat = 1
    @Published private(set) var zoomMinScale: CGFloat = 1
    @Published private(set) var zoomMaxScale: CGFloat = 4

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

    /// スライドショー中は、キー操作・ボタン・メニューのどれからも前後に移動できない
    func next() { guard !isSlideshowRunning else { return }; step(1) }
    func previous() { guard !isSlideshowRunning else { return }; step(-1) }

    /// 次の画像があるか（最後の画像では false。フォルダ内はループしない）
    var canGoNext: Bool {
        guard let index else { return false }
        return index < files.count - 1
    }

    /// 前の画像があるか（最初の画像では false）
    var canGoPrevious: Bool {
        guard let index else { return false }
        return index > 0
    }

    /// 前後へ移動する。端の画像では止まり、反対側の端へは戻らない
    @discardableResult
    private func step(_ delta: Int) -> Bool {
        guard let current = index else { return false }
        let target = current + delta
        guard files.indices.contains(target) else { return false }
        index = target
        return true
    }

    /// サムネイル一覧で選んだ画像を表示する（一覧は開いたまま）
    func select(_ i: Int) {
        guard !isSlideshowRunning, files.indices.contains(i) else { return }
        index = i
    }

    /// サムネイル一覧の表示・非表示。スライドショー中は無効
    func toggleThumbnails() {
        guard !files.isEmpty, !isSlideshowRunning else { return }
        showThumbnails.toggle()
    }

    // MARK: - ゴミ箱

    /// 「今後、この警告を表示しない」がチェックされたら true を保存する
    private static let skipTrashConfirmationKey = "BizenSkipTrashConfirmation"

    /// 確認ダイアログを表示してからゴミ箱へ移動する
    func moveToTrash() {
        guard let url = currentURL else { return }
        if UserDefaults.standard.bool(forKey: Self.skipTrashConfirmationKey) {
            trash(url)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Move “\(url.lastPathComponent)” to the Trash?")
        alert.informativeText = String(localized: "You can restore it from the Trash in the Finder.")
        alert.addButton(withTitle: String(localized: "Move to Trash")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))   // Esc でも閉じられる
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Don’t show this warning again")

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: Self.skipTrashConfirmationKey)
            }
            self?.trash(url)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    /// 「今後、この警告を表示しない」を取り消し、確認ダイアログを再び表示するようにする
    func resetWarnings() {
        UserDefaults.standard.removeObject(forKey: Self.skipTrashConfirmationKey)
    }

    private func trash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        rotations[url] = nil
        guard let removed = files.firstIndex(of: url) else { return }
        files.remove(at: removed)
        if files.count < 2 { stopSlideshow() }
        if files.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current = index {
            index = min(current > removed ? current - 1 : current, files.count - 1)
        }
    }

    // MARK: - スライドショー

    func toggleSlideshow() {
        isSlideshowRunning ? stopSlideshow() : startSlideshow()
    }

    func startSlideshow() {
        guard files.count > 1 else { return }
        isSlideshowRunning = true
        restartSlideshowTimer()
    }

    func stopSlideshow() {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        isSlideshowRunning = false
    }

    private func restartSlideshowTimer() {
        guard isSlideshowRunning else { return }
        slideshowTimer?.invalidate()
        let timer = Timer(timeInterval: Self.slideshowInterval, repeats: true) { [weak self] _ in
            guard let self, let current = self.index, !self.files.isEmpty else { return }
            // スライドショーだけは、最後の画像の次は最初の画像に戻って繰り返す
            self.index = (current + 1) % self.files.count
        }
        RunLoop.main.add(timer, forMode: .common)   // メニュー表示中なども止まらないようにする
        slideshowTimer = timer
    }

    // MARK: - 印刷

    /// 表示中の画像を印刷する。表示上の回転も反映し、用紙に収まるよう縮小する
    func printCurrent() {
        guard let url = currentURL, let source = NSImage(contentsOf: url) else { return }
        let image = Self.rotated(source, quarterTurns: currentRotation)

        let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown

        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        info.orientation = image.size.width > image.size.height ? .landscape : .portrait

        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = url.lastPathComponent
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    /// 90° 単位で回転した画像を作る（1 = 右へ 90°）
    private static func rotated(_ image: NSImage, quarterTurns: Int) -> NSImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let size = image.size
        let newSize = turns % 2 == 0 ? size : NSSize(width: size.height, height: size.width)
        return NSImage(size: newSize, flipped: false) { _ in
            let transform = NSAffineTransform()
            transform.translateX(by: newSize.width / 2, yBy: newSize.height / 2)
            transform.rotate(byDegrees: -CGFloat(turns) * 90)   // AppKit では負の角度が時計回り
            transform.concat()
            image.draw(in: NSRect(x: -size.width / 2, y: -size.height / 2,
                                  width: size.width, height: size.height))
            return true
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
        guard let url = currentURL else { return }
        rotations[url] = (((rotations[url] ?? 0) + delta) % 4 + 4) % 4
    }

    // MARK: - ズーム（キャンバスへ委譲）

    /// キーボード／ボタンでの 1 回あたりの倍率
    private static let zoomStep: CGFloat = 1.15
    func zoomIn() { canvas?.zoom(by: Self.zoomStep) }
    func zoomOut() { canvas?.zoom(by: 1 / Self.zoomStep) }
    func resetZoom() { canvas?.resetZoom() }
    func actualSize() { canvas?.actualSize() }

    /// スライダーから縮尺を指定する
    func setZoomScale(_ scale: CGFloat) {
        zoomScale = scale
        canvas?.setScale(scale)
    }

    /// キャンバスからの縮尺の通知（描画中に呼ばれることがあるので、次のループで反映する）
    func updateZoomState(scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.zoomScale != scale { self.zoomScale = scale }
            if self.zoomMinScale != minScale { self.zoomMinScale = minScale }
            if self.zoomMaxScale != maxScale { self.zoomMaxScale = maxScale }
        }
    }

    /// 矢印キーによるパン
    @discardableResult
    private func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let canvas else { return false }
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

        // Esc: スライドショーを止める
        if event.keyCode == 53, isSlideshowRunning {
            stopSlideshow()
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

        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }

        switch key {
        case "j": next()
        case "k": previous()
        case "h": toggleThumbnails()
        case "+", "=", "i": zoomIn()
        case "-", "o": zoomOut()
        case "0": resetZoom()
        default: return false
        }
        return true
    }
}
