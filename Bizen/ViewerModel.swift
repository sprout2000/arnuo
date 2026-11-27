import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// 画面の状態を持つモデル。画面（SwiftUI・AppKit）からしか使わないので、メインアクターに置く
@MainActor
final class ViewerModel: ObservableObject {
    static let shared = ViewerModel()

    nonisolated static let supportedExtensions: Set<String> = Set([
        "gif", "jpg", "jpeg", "jxl", "png", "svg", "ico", "icns", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp",
        // JPEG 2000・Photoshop・TGA
        "jp2", "j2k", "jpf", "jpx", "psd", "tga"
    ]).union(rawExtensions)

    /// カメラの RAW の拡張子。macOS 標準の RAW 処理で読める、主なカメラメーカーのもの
    nonisolated static let rawExtensions: Set<String> = [
        "dng",                  // Adobe（多くのスマートフォンやカメラ）
        "cr2", "cr3", "crw",    // Canon
        "nef", "nrw",           // Nikon
        "arw", "srf", "sr2",    // Sony
        "raf",                  // Fujifilm
        "orf",                  // OM System・Olympus
        "rw2", "rwl",           // Panasonic・Leica
        "pef",                  // Pentax
        "srw",                  // Samsung
        "3fr", "fff",           // Hasselblad
        "iiq"                   // Phase One
    ]

    /// AVIF は macOS 13 から、JPEG XL は macOS 14 から標準で読めるが、UTType に定数がないので識別子から作る
    nonisolated static let supportedTypes: [UTType] = [.gif, .jpeg, .png, .svg, .ico, .icns, .webP, .heic, .heif, .tiff, .bmp,
                                                       .rawImage]
        + ["public.avif", "public.jpeg-xl", "public.jpeg-2000", "com.adobe.photoshop-image", "com.truevision.tga-image"]
            .compactMap { UTType($0) }

    @Published private(set) var files: [URL] = [] {
        didSet {
            prepareShareFile()
            // 一覧から消えた画像は、比較の対象からも外す（1 枚しか残らなければ、比較をやめる）
            if compareSelection.contains(where: { !files.contains($0) }) {
                compareSelection.removeAll { !files.contains($0) }
                if compareSelection.count < 2 { compareSelection = [] }
            }
        }
    }
    /// 各画像の更新日時。同じ名前で上書きされたことを見分けて、サムネイルを作り直すのに使う
    @Published private(set) var modificationDates: [URL: Date] = [:]
    @Published private(set) var index: Int? {
        // 表示する画像が変わったら、そのファイルがまだあるか確かめる（変更の処理が終わってから）
        didSet {
            DispatchQueue.main.async { [weak self] in self?.checkCurrentFile() }
            prepareShareFile()
        }
    }
    /// ウィンドウ下部のサムネイル一覧（横並び）を表示するか
    @Published var showThumbnails = false
    /// 「設定」パネル（シート）を表示しているか
    @Published var showSettings = false
    /// 「画像のサイズ変更」のパネル（シート）を表示しているか
    @Published var showResize = false
    /// 「テキストの読み取り」のパネルに出す画像（出していなければ nil）
    @Published var textRecognitionTarget: TextRecognitionTarget?
    /// 編集中の画像と、その編集の内容（編集していなければ nil）
    @Published private(set) var editSession: EditSession?
    /// 「プログラムから開く」に並べるアプリ（拡張子ごと。メニューを描くたびに探さないよう覚えておく）
    var openWithApplicationsCache: [String: [URL]] = [:]
    /// 画像ごとの表示上の回転（90° 単位）。ファイルそのものは変更しない
    @Published private var rotations: [URL: Int] = [:] {
        didSet { prepareShareFile() }
    }
    /// スライドショーの実行中か
    @Published private(set) var isSlideshowRunning = false
    private var slideshowTimer: Timer?
    /// スライドショーで次の画像へ進むまでの秒数（「設定」で変更できる）
    nonisolated static let slideshowIntervalKey = "BizenSlideshowInterval"
    /// 前の版の設定「画像を切り替えるときにスライドする」の保存名。
    /// いまは TransitionStyle（なし・スライド・クロスフェード）で選ぶ。前の版でオンにしていたら、スライドとして引き継ぐ
    nonisolated static let slideTransitionKey = "BizenSlideTransition"
    nonisolated static let defaultSlideshowInterval: TimeInterval = 3
    nonisolated static let slideshowIntervalRange: ClosedRange<TimeInterval> = 1...30
    private var slideshowInterval: TimeInterval {
        let value = UserDefaults.standard.object(forKey: Self.slideshowIntervalKey) as? Double
            ?? Self.defaultSlideshowInterval
        return min(max(value, Self.slideshowIntervalRange.lowerBound), Self.slideshowIntervalRange.upperBound)
    }

    /// 画像を表示するメインウィンドウ（キー操作をこのウィンドウだけに効かせるため）
    weak var viewerWindow: NSWindow?

    /// 縮尺の状態。ズーム中は 1 秒に 60 回ほど変わるので、ViewerModel とは別のオブジェクトにして、
    /// 縮尺を表示する部品（縮尺率の欄・スライダー・フルスクリーンのポップアップ）だけが更新されるようにする
    let zoom = ZoomState()

    /// 現在表示中のキャンバス（ズーム操作用）
    weak var canvas: CanvasView?
    /// 開いている画像のフォルダの変更を見張る（消えたファイルを一覧から外すため）
    private var folderWatcher: DispatchSourceFileSystemObject?
    private var watchedFolder: URL?
    /// 見張っているフォルダのファイル記述子。フォルダの名前が変わったり移動されたりしても、
    /// 同じフォルダを指し続けるので、ここから新しい場所を調べられる
    private var watchedFolderFD: Int32?
    private var refreshWork: DispatchWorkItem?
    private var keyMonitor: Any?

    /// 警告をシートで出すウィンドウ（「設定」パネルなどの上ではなく、画像のウィンドウに出す）
    private var alertWindow: NSWindow? { viewerWindow ?? NSApp.keyWindow ?? NSApp.mainWindow }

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

    /// 開いたファイルを「最近開いたファイル」に加えるか（テストでは false にして、
    /// テスト用の一時ファイルが「最近開いたファイル」に並ばないようにする）
    var addsToRecentDocuments = true

    /// 直前に開いたファイルと時刻（同じファイルが続けて 2 回届いたときに、2 回目を無視するため）
    private var lastOpened: (url: URL, time: TimeInterval)?

    @discardableResult
    func open(url: URL) -> Bool {
        let url = url.standardizedFileURL
        // 編集中に別の画像を開いたら、編集はやめる
        editSession = nil
        // Finder から開いたとき、AppDelegate と SwiftUI（onOpenURL）の両方に届くことがある
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastOpened, last.url == url, now - last.time < 1 { return true }
        lastOpened = (url, now)
        guard isSupported(url) else {
            showUnsupportedAlert(for: url)
            return false
        }
        // 隠しファイル（名前が「.」で始まるもの、Finder で隠す設定のもの）は開かない（一覧にも入れていない）
        guard !Self.isHidden(url) else {
            showHiddenFileAlert(for: url)
            return false
        }
        // iCloud Drive などで Mac に実体がないファイルは開かない
        guard Self.isDownloaded(url) else {
            showNotDownloadedAlert(for: url, removedFromList: false)
            return false
        }
        // 拡張子が対応形式でも、中身が読めない画像は開かない
        guard Self.isReadableImage(url) else {
            showUnreadableAlert(for: url, removedFromList: false)
            return false
        }
        let name = url.lastPathComponent
        let folder = url.deletingLastPathComponent()
        let isSameFolder = watchedFolder?.standardizedFileURL.path == folder.standardizedFileURL.path
        // 同じフォルダの画像を開き直したときは、「一覧から外した画像」と「確かめ済み」の記録を引き継ぐ
        // （外した画像が一瞬だけ一覧に戻ったり、中身の確認が最初からやり直しになったりしないように）
        if !isSameFolder {
            rejectedFiles = [:]
            validatedFiles = [:]
        }
        // 自分で開いた画像は、一覧から外していた画像でも対象に戻す
        rejectedFiles = rejectedFiles.filter { $0.key.lastPathComponent != name }

        var list = (Self.imageFiles(in: folder) ?? []).filter { rejectedFiles[$0] == nil }
        var i = list.firstIndex { $0.lastPathComponent == name }
        if i == nil {
            // サンドボックス等でフォルダを列挙できない場合は単独で表示
            list.append(url)
            i = list.count - 1
        }
        files = list
        modificationDates = Self.modificationDates(of: list)
        let listed = Set(list)
        validatedFiles = validatedFiles.filter { listed.contains($0.key) }
        if let i {
            validatedFiles[list[i]] = modificationDates[list[i]] ?? .distantPast   // 開いたファイルは確認済み
        }
        // 新しい一覧が 1 枚だけなら、スライドショーは続けられない
        if files.count < 2 { stopSlideshow() }
        index = i
        // 同じフォルダなら、見張りはそのまま続ける
        if !isSameFolder || folderWatcher == nil {
            watchFolder(folder)
        }
        validateFilesInBackground()
        // Dock アイコンの右クリックメニューに「最近開いたファイル」として並ぶ
        if addsToRecentDocuments {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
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

    nonisolated private static func modificationDates(of urls: [URL]) -> [URL: Date] {
        var dates: [URL: Date] = [:]
        for url in urls {
            if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                dates[url] = date
            }
        }
        return dates
    }

    /// 隠しファイルか（名前が「.」で始まるもの、Finder で隠す設定のもの）
    nonisolated static func isHidden(_ url: URL) -> Bool {
        if url.lastPathComponent.hasPrefix(".") { return true }
        return (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }

    private func showHiddenFileAlert(for url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” can’t be opened because it’s a hidden file.")
        alert.addButton(withTitle: String(localized: "OK"))
        if let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// フォルダ内の対応画像（名前順）。フォルダを読めないときは nil
    /// （テストから使えるよう internal にしている）
    nonisolated static func imageFiles(in folder: URL) -> [URL]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return nil }
        return urls
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            // 「photos.png」のような名前のフォルダは含めない（ファイルだけを対象にする）
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            .filter(isDownloaded)   // Mac に実体がないファイルは一覧に入れない
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func showUnsupportedAlert(for url: URL) {
        let alert = NSAlert()
        alert.messageText = String(localized: "This file can’t be opened")
        alert.informativeText = String(localized: "“\(url.lastPathComponent)” is not a supported format.")
            + "\n" + String(localized: "Supported formats: GIF, JPEG, JPEG XL, PNG, SVG, ICO, ICNS, WebP, HEIC, HEIF, AVIF, TIFF, BMP, JPEG 2000, PSD, TGA, RAW")
        alert.runModal()
    }

    // MARK: - 移動・選択

    /// スライドショー中は、キー操作・ボタン・メニューのどれからも前後に移動できない
    /// 比較表示中も、前後には移動しない（並べている画像が変わらないように）
    func next() { guard !isSlideshowRunning, !isComparing, !isEditing else { return }; step(1) }
    func previous() { guard !isSlideshowRunning, !isComparing, !isEditing else { return }; step(-1) }

    /// 次の画像があるか（最後の画像では false。フォルダ内はループしない）
    var canGoNext: Bool {
        guard !isComparing, !isEditing, let index else { return false }
        return index < files.count - 1
    }

    /// 前の画像があるか（最初の画像では false）
    var canGoPrevious: Bool {
        guard !isComparing, !isEditing, let index else { return false }
        return index > 0
    }

    /// 前後へ移動する。端の画像では止まり、反対側の端へは戻らない
    @discardableResult
    private func step(_ delta: Int, slides: Bool = true) -> Bool {
        guard let current = index else { return false }
        let target = current + delta
        guard files.indices.contains(target) else { return false }
        lastStepDirection = delta < 0 ? -1 : 1
        // 横にスライドして切り替える（スワイプのときは、画像の側がスライドを用意済み）。
        // キーを押し続けて次々に送っているときは、アニメーションせずにすぐ切り替える
        if isNavigationKeyRepeat {
            canvas?.cancelTransition()
        } else if slides {
            canvas?.prepareSlide(direction: delta)
        }
        index = target
        return true
    }

    /// 右から左に書く言語（アラビア語など）で表示しているか。
    /// そのときは画面の左右が入れ替わり、「次」が左側になる
    private var isRightToLeft: Bool {
        NSApp.userInterfaceLayoutDirection == .rightToLeft
    }

    /// トラックパッドのスワイプで移れる前後の画像（1 = 次、-1 = 前）。スライドショー中や端の画像では nil
    func neighborForSwipe(_ direction: Int) -> (url: URL, modified: Date?, quarterTurns: Int)? {
        guard !isSlideshowRunning, !isComparing, let index, files.indices.contains(index + direction) else { return nil }
        let url = files[index + direction]
        return (url, modificationDates[url], rotations[url] ?? 0)
    }

    /// 先読みしておく前後の画像（次・前）。スライドショー中は、最後の次は最初の画像
    func prefetchCandidates() -> [(url: URL, modified: Date?)] {
        guard let index, files.count > 1 else { return [] }
        var indices = [index + 1, index - 1]
        if isSlideshowRunning { indices[0] = (index + 1) % files.count }
        var seen: Set<URL> = [files[index]]
        return indices.compactMap { i in
            guard files.indices.contains(i), seen.insert(files[i]).inserted else { return nil }
            return (files[i], modificationDates[files[i]])
        }
    }

    /// トラックパッドのスワイプで前後の画像へ移る。移れたら true
    func swipe(_ direction: Int) -> Bool {
        guard !isSlideshowRunning, !isComparing else { return false }
        return step(direction < 0 ? -1 : 1, slides: false)
    }

    /// 直前に移動した向き（1 = 次へ、-1 = 前へ）。消えたファイルを飛ばすときに、同じ向きへ進むために使う
    private var lastStepDirection = 1

    /// サムネイル一覧で選んだ画像を表示する（一覧は開いたまま）
    func select(_ i: Int) {
        guard !isSlideshowRunning, files.indices.contains(i) else { return }
        // 一覧の後ろの画像なら「次へ」、前の画像なら「前へ」の向きにスライドする
        if let current = index, current != i {
            canvas?.prepareSlide(direction: i > current ? 1 : -1)
        }
        index = i
    }

    /// サムネイルをクリックしたとき。比較する画像を選んでいる間は、選ぶ・外すを切り替える。
    /// それ以外のときは、その画像を表示する
    func thumbnailTapped(_ i: Int) {
        guard files.indices.contains(i) else { return }
        if compareSelection.isEmpty {
            select(i)
        } else {
            toggleCompare(files[i])
        }
    }

    // MARK: - 比較表示

    /// 一度に並べて比べられる画像の数
    nonisolated static let maxCompareCount = 4

    /// 比較する画像として選んだもの（サムネイルのチェックボックス）。選んだ順に並べる。
    /// 表示中の画像は、ほかの画像を選んだときに自動で先頭に入るので、選んでいるときは必ず 2 枚以上ある
    @Published private(set) var compareSelection: [URL] = []

    /// 画像を並べて比べているか（2 枚以上選んでいるとき）
    var isComparing: Bool { compareSelection.count >= 2 }

    /// 並べて表示する画像（選んだ順。先頭は、比べ始めたときに表示していた画像）
    var compareURLs: [URL] { compareSelection }

    /// これ以上、比較する画像を選べないか（上限まで選んでいる）
    var isCompareSelectionFull: Bool { compareSelection.count >= Self.maxCompareCount }

    /// 比較する画像として選ぶ・外す。上限まで選んでいるときは、新しく選べない。
    /// - まだ何も選んでいないときにほかの画像を選ぶと、表示中の画像も一緒に選び、2 枚を並べる
    ///   （表示中の画像のサムネイルには、チェックボックスを出さない）
    /// - 外して 1 枚だけ残ったら、比較をやめて、残った画像を表示する
    func toggleCompare(_ url: URL) {
        guard !isSlideshowRunning, files.contains(url) else { return }
        if let i = compareSelection.firstIndex(of: url) {
            compareSelection.remove(at: i)
            if compareSelection.count == 1, let remaining = compareSelection.first {
                compareSelection = []
                // スライドせずに切り替える（並べていた画像の 1 枚が、そのまま 1 枚の表示になる）
                index = files.firstIndex(of: remaining)
            }
        } else if compareSelection.isEmpty {
            // 表示中の画像そのものは選ばない（1 枚では比べられない）
            guard let current = currentURL else { return }
            guard url != current else { return }
            compareSelection = [current, url]
        } else {
            guard !isCompareSelectionFull else {
                NSSound.beep()
                return
            }
            compareSelection.append(url)
        }
        // 並べて表示し始めたら、表示中の画像の Exif 情報は閉じる
        if isComparing, isExifShown { exifCloseRequest += 1 }
    }

    /// 比較をやめて、選んだ画像をすべて外す（Esc）。
    /// 表示していた画像が並べた画像に残っていればその画像に戻り、外していれば並べていた先頭の画像を表示する
    func endComparison() {
        if let current = currentURL, !compareSelection.contains(current),
           let first = compareSelection.first, let i = files.firstIndex(of: first) {
            // スライドせずに切り替える（並べていた先頭の画像が、そのまま 1 枚の表示になる）
            index = i
        }
        compareSelection = []
    }

    /// 画像ごとの表示上の回転（比較表示で、回して見ていた画像を同じ向きで並べる）
    func rotation(of url: URL) -> Int {
        rotations[url] ?? 0
    }

    /// サムネイル一覧の表示・非表示。スライドショー中は無効
    /// （フルスクリーンでは一覧を表示しないので、見えないまま切り替わらないよう、フルスクリーン中も無効）
    func toggleThumbnails() {
        // フルスクリーン中も使える（サムネイルバーを画像の上に重ねて表示する）
        guard !files.isEmpty, !isSlideshowRunning else { return }
        showThumbnails.toggle()
    }

    // MARK: - ゴミ箱

    /// 「今後、この警告を表示しない」がチェックされたら true を保存する
    /// 「設定」の「ゴミ箱に移動する前に確認する」と共通（true なら確認しない）
    nonisolated static let skipTrashConfirmationKey = "BizenSkipTrashConfirmation"

    /// 確認ダイアログを表示してからゴミ箱へ移動する
    func moveToTrash() {
        // スライドショー中は無効（ツールバーのボタン・メニューの ⌘Delete とも）
        // 比較表示中も無効（どの画像を移すのかがはっきりしないため）
        guard !isSlideshowRunning, !isComparing, !isEditing, let url = currentURL else { return }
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
        if let window = alertWindow {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private func trash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            // 失敗しても、その画像は一覧から外す（ファイル自体はそのまま残るので、一覧に戻らないよう覚えておく）
            showTrashFailedAlert(for: url, error: error)
            reject(url)
            return
        }
        playTrashSound()   // ゴミ箱に入れられたときだけ鳴らす（失敗したとき・取り消したときは鳴らさない）
        removeFromList(url)
    }

    /// ゴミ箱に入れたときの音（Dock のゴミ箱へドラッグしたときと同じ音）。
    /// システムの音のファイルの場所は公開された決まりではない。
    /// 見つからなければ（将来の macOS で場所が変わったときなど）nil で、音は鳴らさない
    private static let trashSound: NSSound? = {
        let folder = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds"
        for name in ["dock/drag to trash.aif"] {
            let path = folder + "/" + name
            if FileManager.default.isReadableFile(atPath: path),
               let sound = NSSound(contentsOfFile: path, byReference: true) {
                return sound
            }
        }
        return nil
    }()

    /// 「システム設定」→「サウンド」の「ユーザーインターフェイスのサウンドエフェクトを再生」がオンか。
    /// 読めないときはオン（macOS の標準）として扱う
    private static var userInterfaceSoundsEnabled: Bool {
        let value = CFPreferencesCopyAppValue("com.apple.sound.uiaudio.enabled" as CFString,
                                              kCFPreferencesAnyApplication)
        return (value as? NSNumber)?.boolValue ?? true
    }

    /// ゴミ箱に入れたときの音を鳴らす（続けて入れたときは、前の音を止めて最初から鳴らす）
    private func playTrashSound() {
        guard Self.userInterfaceSoundsEnabled, let sound = Self.trashSound else { return }
        sound.stop()
        sound.play()
    }

    /// ゴミ箱への移動に失敗したことを警告する
    private func showTrashFailedAlert(for url: URL, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” couldn’t be moved to the Trash.")
        alert.informativeText = error.localizedDescription
            + "\n\n" + String(localized: "The image has been removed from the list. The file itself was not changed.")
        alert.addButton(withTitle: String(localized: "OK"))
        if let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - ファイルが見つからないとき

    /// フォルダの中身が変わったら（追加・削除・移動・名前の変更など）、警告なしで一覧に反映する
    private func watchFolder(_ folder: URL) {
        folderWatcher?.cancel()
        folderWatcher = nil
        watchedFolder = folder
        watchedFolderFD = nil
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFolderFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        // 見張りの知らせはメインキュー（queue: .main）で届くので、メインアクターの上で動いていると示す
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        folderWatcher = source
    }

    /// 見張っているフォルダの名前が変わったり、移動されたりしたときの新しい場所。変わっていなければ nil。
    /// ゴミ箱へ移されたときは、消えたのと同じに扱う（nil）
    private func movedFolderLocation() -> URL? {
        guard let fd = watchedFolderFD, let old = watchedFolder else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        // 終わりの 0 までを、UTF-8 の文字列として読む
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let path = String(decoding: bytes, as: UTF8.self)
        guard !path.isEmpty, !path.contains("/.Trash/") else { return nil }
        let moved = URL(fileURLWithPath: path, isDirectory: true)
        guard moved.resolvingSymlinksInPath().path != old.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: moved.path) else { return nil }
        return moved
    }

    /// フォルダの新しい場所に合わせて、一覧の画像の URL と、画像ごとの記録（回転・更新日時など）を付け替える。
    /// 表示中の画像や回した向きは、そのまま引き継ぐ
    private func relocateFolder(to folder: URL) {
        // 新しい場所の一覧の URL を使う（あとで一覧を読み直したとき、同じ画像として扱われるように）
        let listed = Self.imageFiles(in: folder) ?? []
        var byName: [String: URL] = [:]
        for url in listed { byName[url.lastPathComponent] = url }
        func moved(_ url: URL) -> URL {
            byName[url.lastPathComponent] ?? folder.appendingPathComponent(url.lastPathComponent)
        }
        func movedKeys<Value>(_ dictionary: [URL: Value]) -> [URL: Value] {
            Dictionary(dictionary.map { (moved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        watchedFolder = folder
        modificationDates = movedKeys(modificationDates)
        rotations = movedKeys(rotations)
        rejectedFiles = movedKeys(rejectedFiles)
        validatedFiles = movedKeys(validatedFiles)
        compareSelection = compareSelection.map(moved)
        files = files.map(moved)   // 並びは変わらないので、index はそのまま
    }

    /// コピー中などは変更の通知が続けて届くので、落ち着いてからまとめて読み直す
    private func scheduleRefresh() {
        refreshWork?.cancel()
        // メインキューで動かす（asyncAfter に渡す）ので、メインアクターの上で動いていると示す
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshFolder() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// フォルダを読み直して一覧を更新する。表示中の画像はそのまま選んでおく
    private func refreshFolder() {
        // フォルダの名前が変わったり、別の場所へ移動されたりしていたら、新しい場所に付け替える
        if let moved = movedFolderLocation() {
            relocateFolder(to: moved)
        }
        guard let folder = watchedFolder else { return }
        guard let listed = Self.imageFiles(in: folder) else {
            // フォルダ自体が消えたなどで読めないときは、なくなった画像だけを外す
            files.filter { !FileManager.default.fileExists(atPath: $0.path) }.forEach(removeFromList)
            return
        }
        let allDates = Self.modificationDates(of: listed)
        // 一覧から外した画像は戻さない。上書きされて更新日時が変わったものだけ、もう一度対象にする
        for (url, date) in rejectedFiles where allDates[url] != date {
            rejectedFiles[url] = nil
        }
        let list = listed.filter { rejectedFiles[$0] == nil }
        let dates = allDates.filter { rejectedFiles[$0.key] == nil }
        guard list != files || dates != modificationDates else { return }
        modificationDates = dates
        // 一覧が変わったら（上書きを含む）、新しいファイルの中身を裏で確かめる
        defer { validateFilesInBackground() }
        // 上書きだけで、並びが変わっていなければここまで（サムネイルは更新日時の変化で作り直される）
        guard list != files else { return }

        let current = currentURL
        let oldIndex = index
        files = list
        rotations = rotations.filter { list.contains($0.key) }
        if files.count < 2 { stopSlideshow() }
        if list.isEmpty {
            index = nil
            showThumbnails = false
        } else if let current, let i = list.firstIndex(of: current) {
            index = i
        } else {
            // 表示中の画像が消えた場合は、同じ位置（なければ最後）の画像を表示する
            index = min(oldIndex ?? 0, list.count - 1)
        }
    }

    /// 表示する画像を確かめる。ファイルがもうない場合や、中身が読めない場合は、警告して一覧から外す
    private func checkCurrentFile() {
        guard let url = currentURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            // フォルダの名前が変わったり、移動されたりしただけなら、新しい場所に付け替える
            // （フォルダの見張りが読み直すより先に、ここで気づくことがある）
            if let moved = movedFolderLocation() {
                relocateFolder(to: moved)
                return
            }
            // 見張っているフォルダで消えたファイルは、警告せずに飛ばして、同じ向きの次の画像を表示する
            // （フォルダの見張りが一覧を作り直すより先に、その画像へ移ったとき。スライドショーも止めない）
            // パスは、シンボリックリンクをたどった形で比べる（/var と /private/var のように、
            // 同じフォルダでも書き方が違うことがあるため）
            if folderWatcher != nil, let watchedFolder,
               url.deletingLastPathComponent().resolvingSymlinksInPath().path
                == watchedFolder.resolvingSymlinksInPath().path {
                skipMissing(url)
            } else {
                showMissingAlert(for: url)
            }
            return
        }
        // 一覧に入ったあとで iCloud だけに戻された（Mac から実体が消えた）場合
        guard Self.isDownloaded(url) else {
            stopSlideshow()
            removeFromList(url)
            showNotDownloadedAlert(for: url, removedFromList: true)
            return
        }
        // 裏の確認ですでに読めると分かっている（上書きされていない）なら、確かめ直さない
        let modified = modificationDates[url] ?? .distantPast
        if validatedFiles[url] == modified { return }
        // ネットワーク上のフォルダなどで画面が止まらないよう、中身の確認は裏で行う
        // ImageIO の内部の処理（.default）を待つことがあるので、優先度の逆転にならないよう .default に固定する
        // （.enforceQoS がないと、頼んだメインスレッドの高い優先度が引き継がれてしまう）
        Task { [weak self] in
            let readable = await Task.detached(priority: .medium) { ViewerModel.isReadableImage(url) }.value
            guard let self, self.files.contains(url) else { return }
            if readable {
                self.validatedFiles[url] = modified
                return
            }
            // 確認している間に別の画像へ移っていたら、警告は出さずに一覧から外す
            let isCurrent = self.currentURL == url
            if isCurrent { self.stopSlideshow() }
            self.reject(url)
            if isCurrent { self.showUnreadableAlert(for: url, removedFromList: true) }
        }
    }

    /// 消えたファイルを一覧から外して飛ばす。「前へ」で移ってきたときは、さらに前の画像を表示する
    private func skipMissing(_ url: URL) {
        guard let removed = files.firstIndex(of: url) else { return }
        removeFromList(url)
        if lastStepDirection < 0, !files.isEmpty {
            index = max(0, removed - 1)
        }
    }

    private func showMissingAlert(for url: URL) {
        stopSlideshow()   // 警告が次々に出ないよう、スライドショーは止める
        removeFromList(url)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” can’t be found.")
        alert.informativeText = String(localized: "The file may have been moved, renamed, or deleted. The image has been removed from the list.")
        alert.addButton(withTitle: String(localized: "OK"))
        if let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// 中身が画像として読めないことを警告する
    private func showUnreadableAlert(for url: URL, removedFromList: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” can’t be opened.")
        alert.informativeText = removedFromList
            ? String(localized: "The file may be damaged, or it may not be an image. The image has been removed from the list.")
            : String(localized: "The file may be damaged, or it may not be an image.")
        alert.addButton(withTitle: String(localized: "OK"))
        if let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Mac に実体がない（ダウンロードされていない）ことを警告する
    private func showNotDownloadedAlert(for url: URL, removedFromList: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” can’t be opened because it isn’t downloaded to this Mac.")
        alert.informativeText = removedFromList
            ? String(localized: "Download it in the Finder, then open it again. The image has been removed from the list.")
            : String(localized: "Download it in the Finder, then open it again.")
        alert.addButton(withTitle: String(localized: "OK"))
        if let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Mac に実体があるか。iCloud Drive などのファイルで、ダウンロードされていなければ false
    /// （ファイルの中身は読まないので、確かめてもダウンロードは始まらない）
    nonisolated static func isDownloaded(_ url: URL) -> Bool {
        // URL は読み取った値を覚えているので、最新の状態を読み直す
        var url = url
        url.removeAllCachedResourceValues()
        guard let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus else { return true }   // iCloud のファイルではない
        return status != .notDownloaded
    }

    // MARK: - 中身の確認（ImageIO）

    /// 中身を確かめて、読める画像だったファイルと、確かめたときの更新日時
    private var validatedFiles: [URL: Date] = [:]
    /// 読めなかった・ゴミ箱に移せなかったなどで一覧から外したファイルと、外したときの更新日時。
    /// フォルダを読み直しても一覧に戻さない（上書きされて更新日時が変わったら、また対象にする）
    private var rejectedFiles: [URL: Date] = [:]
    /// フォルダを開き直すなどで古くなった裏の確認を打ち切るための番号
    private var validationGeneration = 0

    /// 一覧の画像の中身を裏で少しずつ確かめ、読めないものを一覧から外す（警告は出さない）
    private func validateFilesInBackground() {
        validationGeneration += 1
        let generation = validationGeneration
        let dates = modificationDates
        let targets = files.filter { validatedFiles[$0] != (dates[$0] ?? .distantPast) }
        guard !targets.isEmpty else { return }

        // 裏の確認は急がないので .utility に固定する（頼んだメインスレッドの優先度を引き継がないように）
        Task { [weak self] in
            let batchSize = 20
            for start in stride(from: 0, to: targets.count, by: batchSize) {
                // 新しい確認が始まっていたら、ここで打ち切る
                guard let model = self, generation == model.validationGeneration else { return }
                _ = model

                let batch = Array(targets[start..<min(start + batchSize, targets.count)])
                let results = await Task.detached(priority: .utility) {
                    batch.map { ($0, ViewerModel.isReadableImage($0)) }
                }.value
                guard let self, generation == self.validationGeneration else { return }
                for (url, readable) in results {
                    if readable {
                        self.validatedFiles[url] = dates[url] ?? .distantPast
                    } else if url != self.currentURL {
                        // 表示中の画像は、表示の前の確認（警告あり）に任せる
                        self.reject(url)
                    }
                }
            }
        }
    }

    /// ImageIO で実際に読める画像か。ファイル全体ではなく、先頭部分だけを読んで形式を見分ける
    nonisolated static func isReadableImage(_ url: URL) -> Bool {
        // 確認の途中で Mac から実体が消えたファイルは、読むとダウンロードが始まるので確かめない
        // （一覧からは、表示の前の確認で外れる）
        if let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus, status == .notDownloaded {
            return true
        }
        // SVG は ImageIO で扱えないので、先頭部分に <svg があるかで見分ける
        if url.pathExtension.lowercased() == "svg" {
            return isSVG(url)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0 else { return false }
        return true
    }

    /// ファイルは残ったまま一覧から外す画像を覚えておき、一覧から外す
    private func reject(_ url: URL) {
        rejectedFiles[url] = modificationDates[url] ?? Self.modificationDates(of: [url])[url] ?? .distantPast
        removeFromList(url)
    }

    /// SVG ファイルか。長いコメントや DOCTYPE が先頭にあっても見つけられるよう 64KB まで読み、
    /// UTF-16 で保存されたもの（先頭に BOM があるもの）にも対応する
    nonisolated private static func isSVG(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 * 1024), !head.isEmpty else { return false }
        let text: String
        let isLittleEndian = head.starts(with: [0xFF, 0xFE])
        if isLittleEndian || head.starts(with: [0xFE, 0xFF]) {
            // UTF-16 は 2 バイトずつ組み合わせて文字にする（LE は下位バイトが先、BE は上位バイトが先）
            let body = Array(head.dropFirst(2))
            let units = stride(from: 0, to: body.count - 1, by: 2).map { i -> UInt16 in
                isLittleEndian ? UInt16(body[i]) | UInt16(body[i + 1]) << 8
                               : UInt16(body[i]) << 8 | UInt16(body[i + 1])
            }
            text = String(decoding: units, as: UTF16.self)
        } else {
            text = String(decoding: head, as: UTF8.self)
        }
        return text.range(of: "<svg", options: .caseInsensitive) != nil
    }

    /// 画像を一覧（サムネイル一覧と前後の移動先）から外し、表示中の画像を選び直す
    /// （テストから使えるよう internal にしている）
    func removeFromList(_ url: URL) {
        rotations[url] = nil
        modificationDates[url] = nil
        validatedFiles[url] = nil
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

    // MARK: - 閉じる

    /// 開いている画像をすべて閉じ、フォルダの見張りや裏の確認もやめる。
    /// テストの後片付けで使う（テスト用のフォルダを消したあとに、消えた画像の警告が出ないように）
    func close() {
        stopSlideshow()
        folderWatcher?.cancel()
        folderWatcher = nil
        watchedFolder = nil
        watchedFolderFD = nil
        refreshWork?.cancel()
        refreshWork = nil
        validationGeneration += 1   // 実行中の裏の確認の結果を捨てる
        files = []
        compareSelection = []
        modificationDates = [:]
        index = nil
    }

    // MARK: - 共有

    /// 共有用のファイルを見分けるもの（画像・回した回数・更新日時）
    private struct ShareKey: Hashable {
        let url: URL
        let quarterTurns: Int
        let modified: Date?
    }

    /// 回した向きで作った、共有用のファイル
    @Published private var shareFiles: [ShareKey: URL] = [:]
    /// 作っている途中の共有用のファイル（同じものを二重に作らないように）
    private var preparingShareFiles: Set<ShareKey> = []
    /// 少し待ってから共有用のファイルを作る処理（続けて回したときは、前のものを取り消す）
    private var shareWork: DispatchWorkItem?
    /// 回してから共有用のファイルを作り始めるまでの待ち時間（秒）
    private static let shareDelay: TimeInterval = 0.4

    /// 共有用のファイルを置くフォルダ。前回の起動で残ったものは、最初に使うときに消す
    nonisolated private static let shareRoot: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BizenShare", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    private var currentShareKey: ShareKey? {
        guard let url = currentURL else { return nil }
        return ShareKey(url: url, quarterTurns: rotations[url] ?? 0, modified: modificationDates[url])
    }

    /// 共有するファイル（ツールバーの共有ボタン）。
    /// 回していなければ元のファイル。回して見ているときは、回した向きにしたコピー
    /// （まだ作っている途中なら nil。共有ボタンは選べない）
    var shareURL: URL? {
        // 比較表示中と編集中は共有しない（どの画像を共有するのかがはっきりしないため）
        guard !isComparing, !isEditing, let key = currentShareKey else { return nil }
        if key.quarterTurns == 0 { return key.url }
        return shareFiles[key]
    }

    /// 表示中の画像を回して見ているなら、回した向きの共有用のファイルを裏で作っておく。
    /// 続けて回したときや、すぐ別の画像に移ったときに作らないよう、少し待ってから作る。
    /// 表示中の画像のもの以外は消す（一時フォルダにたまらないように）
    private func prepareShareFile() {
        removeStaleShareFiles()
        shareWork?.cancel()
        shareWork = nil
        guard let key = currentShareKey, key.quarterTurns != 0,
              shareFiles[key] == nil, !preparingShareFiles.contains(key) else { return }
        // メインキューで動かす（asyncAfter に渡す）ので、メインアクターの上で動いていると示す
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentShareKey == key else { return }
                self.makeShareFile(for: key)
            }
        }
        shareWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shareDelay, execute: work)
    }

    /// 表示中の画像（いまの向き）のもの以外の、共有用のファイルを消す
    private func removeStaleShareFiles() {
        let current = currentShareKey
        let stale = shareFiles.filter { $0.key != current }
        guard !stale.isEmpty else { return }
        for (key, file) in stale where file != key.url {   // 作れずに元のファイルを使っているものは消さない
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        shareFiles = shareFiles.filter { $0.key == current }
    }

    /// 回した向きの共有用のファイルを、裏で作る
    private func makeShareFile(for key: ShareKey) {
        preparingShareFiles.insert(key)
        let folder = Self.shareRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // ImageIO の内部の処理と優先度をそろえる（優先度の逆転を避ける。画像の読み込みと同じ）
        Task { [weak self] in
            // 作れなかったときは、元のファイルを共有する
            let made = await Task.detached(priority: .medium) {
                ViewerModel.makeRotatedCopy(of: key.url, quarterTurns: key.quarterTurns, in: folder) ?? key.url
            }.value
            guard let self else { return }
            self.preparingShareFiles.remove(key)
            // 作っている間に別の画像に移ったり、向きを変えたりしていたら、使わずに消す
            guard self.currentShareKey == key else {
                if made != key.url { try? FileManager.default.removeItem(at: folder) }
                return
            }
            self.shareFiles[key] = made
        }
    }

    /// 回した向きのコピーを folder に作る。
    /// JPEG・HEIC・HEIF・TIFF は、画像には手を加えず、向きの情報（EXIF）だけを書き換えてコピーする（画質が落ちない）。
    /// それ以外（PNG・GIF・WebP など、向きの情報を見ないアプリが多い形式）は、回した画像を PNG で書き出す
    /// - Parameter quarterTurns: Bizen の中で右に回した回数（1〜3）
    nonisolated static func makeRotatedCopy(of url: URL, quarterTurns: Int, in folder: URL) -> URL? {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) else { return nil }

        let losslessTypes: [UTType] = [.jpeg, .heic, .heif, .tiff]
        if let utType = UTType(type as String), losslessTypes.contains(where: { utType.conforms(to: $0) }) {
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = props?[kCGImagePropertyOrientation] as? Int ?? 1
            let destinationURL = folder.appendingPathComponent(url.lastPathComponent)
            if let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) {
                let options: [CFString: Any] = [
                    kCGImageDestinationOrientation: rotatedOrientation(orientation, quarterTurns: turns)
                ]
                if CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) {
                    return destinationURL
                }
            }
        }

        // 回した画像を PNG で書き出す（名前は「元の名前.png」）
        guard let image = CanvasView.decodeImage(at: url)?.image,   // EXIF の向きは反映済み
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let rotated = rotate(cgImage, quarterTurns: turns) else { return nil }
        let destinationURL = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("png")
        guard let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, rotated, nil)
        return CGImageDestinationFinalize(destination) ? destinationURL : nil
    }

    /// EXIF の向き（1〜8）を、右（時計回り）に quarterTurns 回まわしたときの向き
    nonisolated static func rotatedOrientation(_ orientation: Int, quarterTurns: Int) -> Int {
        // 右に1回まわしたときの向き（左右反転を含む向きも、反転したまま回る）
        let clockwise = [1: 6, 2: 7, 3: 8, 4: 5, 5: 2, 6: 3, 7: 4, 8: 1]
        var result = (1...8).contains(orientation) ? orientation : 1
        for _ in 0..<(((quarterTurns % 4) + 4) % 4) {
            result = clockwise[result] ?? 1
        }
        return result
    }

    /// 画像を右（時計回り）に 90° ずつ回す
    nonisolated static func rotate(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let w = image.width, h = image.height
        let newWidth = turns % 2 == 0 ? w : h
        let newHeight = turns % 2 == 0 ? h : w
        // 色空間は元の画像のもの（RGB 以外なら sRGB）
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: newWidth, height: newHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .none   // 90° ずつなので、ピクセルはそのまま移すだけ
        // 中心を原点にして回す（CGContext は上が y の正の向きなので、時計回りは負の角度）
        context.translateBy(x: CGFloat(newWidth) / 2, y: CGFloat(newHeight) / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(image, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2,
                                       width: CGFloat(w), height: CGFloat(h)))
        return context.makeImage()
    }

    // MARK: - スライドショー

    /// フルスクリーンにする・解除する（下部ツールバーの右端のボタン）
    func toggleFullScreen() {
        viewerWindow?.toggleFullScreen(nil)
    }

    /// スライドショーボタン: 始めるときはフルスクリーンにし、止めるときはフルスクリーンも解除する
    /// （フルスクリーンを終えるとスライドショーも終わる）
    func toggleSlideshow() {
        // 比較表示中は始めない（止めるのは、いつでもできる）
        if isComparing || isEditing, !isSlideshowRunning { return }
        if isSlideshowRunning {
            stopSlideshow()
            // フルスクリーン中に下部ツールバーのボタンで止めたときは、元の画面に戻る
            if let window = viewerWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            return
        }
        guard !isSlideshowStarting else { return }
        // 拡大していたら、まずウィンドウに合わせた表示に戻し（アニメーション 0.25 秒）、戻し終えてからスライドショーに入る
        if let canvas, !canvas.isFittedToWindow {
            isSlideshowStarting = true
            canvas.resetZoom(byUser: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.isSlideshowStarting = false
                self.beginSlideshowInFullScreen()
            }
        } else {
            beginSlideshowInFullScreen()
        }
    }

    /// 拡大を戻している間（スライドショーに入る直前）は true。続けてボタンを押しても二重に始めない
    private var isSlideshowStarting = false

    private func beginSlideshowInFullScreen() {
        startSlideshow()
        if isSlideshowRunning, let window = viewerWindow, !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    /// スライドショーのクロスフェードにかける時間（秒）
    private static let slideshowFadeDuration: TimeInterval = 0.5

    func startSlideshow() {
        guard files.count > 1, !isComparing, !isEditing else { return }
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
        let timer = makeMainTimer(interval: slideshowInterval, repeats: true) { [weak self] _ in
            guard let self, let current = self.index, !self.files.isEmpty else { return }
            // スライドショーだけは、最後の画像の次は最初の画像に戻って繰り返す
            self.lastStepDirection = 1
            // スライドショーでは、設定にかかわらずクロスフェードで切り替える（写真を眺めるので、ゆっくりめに）
            self.canvas?.prepareSlide(direction: 1, style: .crossfade, duration: Self.slideshowFadeDuration)
            self.index = (current + 1) % self.files.count
        }
        RunLoop.main.add(timer, forMode: .common)   // メニュー表示中なども止まらないようにする
        slideshowTimer = timer
    }

    /// 「設定」で間隔が変わったら、実行中のスライドショーにもすぐ反映する
    func slideshowIntervalDidChange() {
        restartSlideshowTimer()
    }

    // MARK: - 印刷

    /// 表示中の画像を印刷する。表示上の回転も反映し、用紙に収まるよう縮小する
    func printCurrent() {
        // 表示と同じ読み込み方（EXIF の向きを反映）で読む
        // 比較表示中は印刷しない（どの画像を印刷するのかがはっきりしないため）
        guard !isComparing, !isEditing, let url = currentURL,
              let source = CanvasView.decodeImage(at: url)?.image else { return }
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
        if let window = alertWindow {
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
        guard !isComparing, !isEditing, let url = currentURL else { return }
        rotations[url] = (((rotations[url] ?? 0) + delta) % 4 + 4) % 4
    }

    // MARK: - ズーム（キャンバスへ委譲）

    /// キーボード／ボタンでの 1 回あたりの倍率
    private static let zoomStep: CGFloat = 1.15
    func zoomIn() { canvas?.zoom(by: Self.zoomStep) }
    func zoomOut() { canvas?.zoom(by: 1 / Self.zoomStep) }
    func resetZoom() { canvas?.resetZoom() }
    func actualSize() { canvas?.actualSize() }

    /// 「実際のサイズ」ボタン: ウィンドウに合わせた表示なら実際のサイズ（1:1）に、
    /// それ以外（拡大・縮小している）ならウィンドウに合わせた表示に切り替える
    func toggleActualSize() {
        guard let canvas else { return }
        if canvas.isFittedToWindow {
            canvas.actualSize()
        } else {
            canvas.resetZoom()
        }
    }

    /// スライダーから縮尺を指定する
    func setZoomScale(_ scale: CGFloat) {
        zoom.scale = scale
        canvas?.setScale(scale)
    }

    /// キャンバスからの縮尺の通知（描画中に呼ばれることがあるので、次のループで反映する）
    func updateZoomState(scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        DispatchQueue.main.async { [weak self] in
            self?.zoom.update(scale: scale, minScale: minScale, maxScale: maxScale)
        }
    }

    /// 矢印キーによるパン
    @discardableResult
    private func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let canvas else { return false }
        canvas.pan(dx: dx, dy: dy)
        return true
    }

    // MARK: - Exif のポップオーバー

    /// Exif のポップオーバーを開いているか（開いている間は、キー操作を変える）
    private var isExifShown = false
    /// Exif のポップオーバーを閉じるよう、下部ツールバーに頼む（値が変わったら閉じる）
    @Published private(set) var exifCloseRequest = 0

    /// 下部ツールバーから、Exif のポップオーバーを開いた・閉じたことを知らせてもらう
    func exifShownChanged(_ shown: Bool) {
        isExifShown = shown
    }

    // MARK: - キーボード

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    /// いま処理しているキーが、押し続けによる繰り返しか（そのときは切り替えのアニメーションをしない）
    private var isNavigationKeyRepeat = false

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
        // ⌘← / ⌘→: 前・次の画像へ移動（J / K と同じ）。
        // 右から左に書く言語（アラビア語など）では、画面の並びに合わせて ← が次、→ が前
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            // ⌘C: 表示中の画像をコピー（キーボードの配列に関係なく「C」のキーで）
            if event.characters?.lowercased() == "c" {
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

        guard let key = event.characters?.lowercased() else { return false }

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

// MARK: - 名前を付けて保存・画像のサイズ変更・ほかのアプリで開く

/// 「名前を付けて保存」と「画像のサイズ変更」で書き出せる形式
enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg, png, heic, tiff

    var id: String { rawValue }

    var type: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .tiff: .tiff
        }
    }

    /// 保存の画面の「形式」に出す名前
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
        case .tiff: "TIFF"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .tiff: "tiff"
        }
    }

    /// 元の画像に合う形式。そのままでは書き出せない形式なら、写真（RAW）は JPEG、それ以外は PNG にする
    nonisolated static func matching(_ url: URL) -> ExportFormat {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier) else { return .png }
        if type.conforms(to: .rawImage) || type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heic }
        if type.conforms(to: .tiff) { return .tiff }
        return .png
    }
}

extension ViewerModel {
    /// 名前を付けて保存・サイズ変更・ほかのアプリで開くを使えるか
    /// （比較表示中やスライドショー中は、どの画像が対象かがはっきりしないので使えない）
    var canExport: Bool {
        currentURL != nil && !isComparing && !isSlideshowRunning && !isEditing
    }

    // MARK: 編集

    /// 編集画面を開いているか
    var isEditing: Bool { editSession != nil }

    /// 表示中の画像の編集を始める。回して見ていれば、その向きから始める
    func startEditing() {
        guard canExport, let url = currentURL else { return }
        if isExifShown { exifCloseRequest += 1 }
        editSession = EditSession(url: url, quarterTurns: currentRotation)
    }

    /// 編集をやめて、ふだんの表示に戻る（編集の内容は捨てる）
    func endEditing() {
        editSession = nil
    }

    /// 編集した画像を、名前と形式を選んでコピーとして保存する。保存できたら編集を終える（元のファイルは変えない）
    func saveEditedCopy() {
        guard let session = editSession else { return }
        let url = session.url
        let settings = session.settings
        // 背景を消したときは、透明を残せる PNG を最初に選んでおく
        let preferred: ExportFormat? = settings.background == .remove ? .png : nil
        presentSavePanel(for: url, size: nil, suffix: "-edited", preferredFormat: preferred, export: { destination, format in
            EditRenderer.export(from: url, settings: settings, to: destination, format: format)
        }, completion: { [weak self] in
            self?.endEditing()
        })
    }

    /// 表示中の画像を、名前と形式を選んで保存する。回して見ていれば、その向きで保存する
    func saveAs() {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        presentSavePanel(for: url, size: nil, export: { destination, format in
            ViewerModel.exportImage(from: url, quarterTurns: quarterTurns, maxPixel: nil,
                                    to: destination, format: format)
        })
    }

    /// 表示中の画像を、指定した大きさに縮小して保存する（元のファイルは変えない）
    func saveResized(width: Int, height: Int) {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        let maxPixel = max(width, height)
        presentSavePanel(for: url, size: (width, height), export: { destination, format in
            ViewerModel.exportImage(from: url, quarterTurns: quarterTurns, maxPixel: maxPixel,
                                    to: destination, format: format)
        })
    }

    /// サイズ変更の元にする、表示中の画像の大きさ（EXIF の向きと、表示上の回転を反映したピクセル数）
    var currentExportSize: (width: Int, height: Int)? {
        guard let url = currentURL else { return nil }
        return Self.exportSize(of: url, quarterTurns: currentRotation)
    }

    /// 保存の画面を出し、選んだ場所と形式で書き出す
    /// - Parameters:
    ///   - url: 元の画像（最初に出す名前と形式、保存先のフォルダに使う）
    ///   - export: 書き出す処理（裏のスレッドで動かす）
    ///   - completion: 保存できたときに呼ぶ
    private func presentSavePanel(for url: URL, size: (width: Int, height: Int)?, suffix: String? = nil,
                                  preferredFormat: ExportFormat? = nil,
                                  export: @escaping @Sendable (URL, ExportFormat) -> Bool,
                                  completion: (() -> Void)? = nil) {
        let panel = NSSavePanel()
        let accessory = SaveFormatAccessory(panel: panel, format: preferredFormat ?? ExportFormat.matching(url))
        panel.accessoryView = accessory.view
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = Self.exportFileName(for: url, format: accessory.format, size: size, suffix: suffix)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let format = accessory.format
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) { export(destination, format) }.value
            if saved {
                completion?()
            } else {
                self?.showSaveFailedAlert(for: destination)
            }
        }
    }

    private func showSaveFailedAlert(for url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The image couldn’t be saved.")
        alert.informativeText = url.lastPathComponent
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    /// 保存の画面に最初に出す名前。サイズ変更では、名前の後ろに大きさを付ける（例: photo-1280x853.jpg）
    nonisolated static func exportFileName(for url: URL, format: ExportFormat,
                                           size: (width: Int, height: Int)?, suffix: String? = nil) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if let size { name += "-\(size.width)x\(size.height)" }
        if let suffix { name += suffix }
        return name + "." + format.fileExtension
    }

    /// 画像の大きさ（EXIF の向きと、表示上の回転を反映したピクセル数）
    nonisolated static func exportSize(of url: URL, quarterTurns: Int) -> (width: Int, height: Int)? {
        var size: (width: Int, height: Int)?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            size = (5...8).contains(orientation) ? (h, w) : (w, h)
        } else if let decoded = CanvasView.decodeImage(at: url) {
            // SVG など ImageIO で読めない形式
            size = (Int(decoded.size.width.rounded()), Int(decoded.size.height.rounded()))
        }
        guard let size, size.width > 0, size.height > 0 else { return nil }
        return quarterTurns % 2 == 0 ? size : (size.height, size.width)
    }

    /// 幅を決めたときの高さ（縦横の比を保つ。1 ピクセル未満にはしない）
    nonisolated static func resizedHeight(forWidth width: Int, original: (width: Int, height: Int)) -> Int {
        guard original.width > 0 else { return 1 }
        return max(1, Int((Double(width) * Double(original.height) / Double(original.width)).rounded()))
    }

    /// 高さを決めたときの幅（縦横の比を保つ。1 ピクセル未満にはしない）
    nonisolated static func resizedWidth(forHeight height: Int, original: (width: Int, height: Int)) -> Int {
        guard original.height > 0 else { return 1 }
        return max(1, Int((Double(height) * Double(original.width) / Double(original.height)).rounded()))
    }

    /// 画像を書き出す。EXIF の向きと表示上の回転を画像そのものに反映し、maxPixel があれば長い辺をその大きさに縮める。
    /// Exif・GPS などの情報は引き継ぐ。元のファイルに上書きするときも、書き終えてから入れ替えるので安全
    nonisolated static func exportImage(from url: URL, quarterTurns: Int, maxPixel: Int?,
                                        to destinationURL: URL, format: ExportFormat) -> Bool {
        guard let decoded = CanvasView.decodeImage(at: url, maxPixel: maxPixel),
              let cgImage = decoded.cgImage
                ?? decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        // ImageIO で読めない形式（SVG・GIF など）は、読み込みでは縮めていないので、ここで縮める
        var image = cgImage
        if let maxPixel, max(image.width, image.height) > maxPixel {
            guard let scaled = scaled(image, maxPixel: maxPixel) else { return false }
            image = scaled
        }
        guard let rotated = rotate(image, quarterTurns: quarterTurns) else { return false }
        return writeImage(rotated, metadataFrom: url, to: destinationURL, format: format)
    }

    /// 画像をファイルに書き出す。元の画像の Exif などの情報を引き継ぐ。
    /// 同じフォルダの隠しファイルに書き終えてから入れ替えるので、上書きでも途中で失敗して壊れることはない
    nonisolated static func writeImage(_ image: CGImage, metadataFrom url: URL,
                                       to destinationURL: URL, format: ExportFormat) -> Bool {
        // JPEG は透明を扱えないので、透明な部分は白にする（そのままだと黒になる）
        var image = image
        if format == .jpeg, let flattened = flattenedOnWhite(image) { image = flattened }
        let folder = destinationURL.deletingLastPathComponent()
        // 同じフォルダの隠しファイルに書いてから入れ替える（一覧には出ない）
        let temporaryURL = folder.appendingPathComponent(".bizen-\(UUID().uuidString).\(format.fileExtension)")
        guard let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL, format.type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, exportProperties(of: url, format: format) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporaryURL)
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: temporaryURL)
            } else {
                try FileManager.default.moveItem(at: temporaryURL, to: destinationURL)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            return false
        }
    }

    /// 書き出す画像に付ける情報。元の画像の Exif・GPS・IPTC を引き継ぎ、向きは「そのまま」にする
    /// （向きは画像そのものに反映済み）
    nonisolated private static func exportProperties(of url: URL, format: ExportFormat) -> [CFString: Any] {
        var properties: [CFString: Any] = [:]
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                // 大きさは変わることがあるので、古い値は残さない
                exif[kCGImagePropertyExifPixelXDimension] = nil
                exif[kCGImagePropertyExifPixelYDimension] = nil
                properties[kCGImagePropertyExifDictionary] = exif
            }
            for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let value = props[key] { properties[key] = value }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        properties[kCGImagePropertyOrientation] = 1
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.9
        }
        return properties
    }

    /// 透明な部分のある画像を、白の上に重ねた画像にする（透明な部分がなければ nil）
    nonisolated static func flattenedOnWhite(_ image: CGImage) -> CGImage? {
        let alphaInfos: [CGImageAlphaInfo] = [.first, .last, .premultipliedFirst, .premultipliedLast]
        guard alphaInfos.contains(image.alphaInfo) else { return nil }
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    /// 長い辺が maxPixel になるよう縮める
    nonisolated static func scaled(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard maxPixel > 0, longest > maxPixel else { return image }
        let ratio = Double(maxPixel) / Double(longest)
        let width = max(1, Int((Double(image.width) * ratio).rounded()))
        let height = max(1, Int((Double(image.height) * ratio).rounded()))
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: 画像をコピー

    /// 表示中の画像をクリップボードにコピーする（⌘C）。回して見ていれば、その向きの画像にする。
    /// 画像として貼り付けるアプリ（PNG・TIFF）と、ファイルとして貼り付けるアプリ（Finder など）の両方に対応する
    func copyCurrentImage() {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        Task {
            let data = await Task.detached(priority: .userInitiated) {
                ViewerModel.pasteboardData(for: url, quarterTurns: quarterTurns)
            }.value
            guard let data else {
                NSSound.beep()
                return
            }
            let item = NSPasteboardItem()
            item.setData(data.png, forType: .png)
            item.setData(data.tiff, forType: .tiff)
            // 回していなければ、元のファイルとしても貼り付けられるようにする
            if quarterTurns == 0 { item.setString(url.absoluteString, forType: .fileURL) }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
        }
    }

    /// クリップボードに載せる画像のデータ（PNG と TIFF）
    nonisolated static func pasteboardData(for url: URL, quarterTurns: Int) -> (png: Data, tiff: Data)? {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 8192),
              let png = encode(image, type: .png),
              let tiff = encode(image, type: .tiff) else { return nil }
        return (png, tiff)
    }

    /// 画像を読み込み、表示上の回転を反映した CGImage にする（EXIF の向きも反映する）
    nonisolated static func decodedImage(at url: URL, quarterTurns: Int, maxPixel: Int?) -> CGImage? {
        guard let decoded = CanvasView.decodeImage(at: url, maxPixel: maxPixel),
              let cgImage = decoded.cgImage
                ?? decoded.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var image = cgImage
        if let maxPixel, max(image.width, image.height) > maxPixel {
            guard let scaled = scaled(image, maxPixel: maxPixel) else { return nil }
            image = scaled
        }
        return rotate(image, quarterTurns: quarterTurns)
    }

    /// 画像をファイルの形式のデータにする
    nonisolated static func encode(_ image: CGImage, type: UTType) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: テキストの読み取り

    /// 表示中の画像の文字を読み取り、パネルに出す
    func recognizeTextInCurrentImage() {
        guard canExport, let url = currentURL else { return }
        textRecognitionTarget = TextRecognitionTarget(url: url, quarterTurns: currentRotation)
    }

    /// 画像の中の文字を読み取る（macOS の Vision を使う。処理は Mac の中で行う）。1 行ずつの文字の並び
    nonisolated static func recognizeText(in url: URL, quarterTurns: Int) -> [String] {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 4096) else { return [] }
        return TextRecognizer.recognize(in: image)
    }

    // MARK: 壁紙に設定

    /// 表示中の画像を、すべての画面のデスクトップピクチャにする。回して見ていれば、その向きの画像にする
    func setCurrentImageAsDesktopPicture() {
        guard canExport, let url = currentURL else { return }
        let quarterTurns = currentRotation
        Task { [weak self] in
            let file = await Task.detached(priority: .userInitiated) {
                ViewerModel.desktopPictureFile(for: url, quarterTurns: quarterTurns,
                                               folder: ViewerModel.desktopPictureFolder)
            }.value
            guard let self else { return }
            guard let file else {
                self.showDesktopPictureFailedAlert()
                return
            }
            do {
                for screen in NSScreen.screens {
                    try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: [:])
                }
            } catch {
                self.showDesktopPictureFailedAlert()
            }
        }
    }

    /// 回したり形式を変えたりした壁紙を置く場所（~/Library/Application Support/Bizen/Desktop Pictures）
    nonisolated static var desktopPictureFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bizen", isDirectory: true)
            .appendingPathComponent("Desktop Pictures", isDirectory: true)
    }

    /// 壁紙にするファイル。macOS がそのまま使える形式で、回していなければ元のファイルを使う。
    /// それ以外は、向きを反映した HEIC を folder に作る（前に作ったものは消す）
    nonisolated static func desktopPictureFile(for url: URL, quarterTurns: Int, folder: URL) -> URL? {
        let usable: [UTType] = [.jpeg, .png, .heic, .heif, .tiff]
        if quarterTurns == 0, let type = UTType(filenameExtension: url.pathExtension),
           usable.contains(where: { type.conforms(to: $0) }) {
            return url
        }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        // 名前を毎回変える（同じ名前だと、macOS が前の壁紙を使い続けることがある）
        let name = url.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString.prefix(8) + ".heic"
        let destination = folder.appendingPathComponent(name)
        guard exportImage(from: url, quarterTurns: quarterTurns, maxPixel: nil, to: destination, format: .heic)
        else { return nil }
        let old = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in old where file.lastPathComponent != name {
            try? fileManager.removeItem(at: file)
        }
        return destination
    }

    private func showDesktopPictureFailedAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The desktop picture couldn’t be set.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    // MARK: ほかのアプリで開く

    /// 表示中の画像を開けるアプリ。いつも使うアプリ（既定のアプリ）を先頭にし、Bizen 自身は除く
    func applicationsForCurrentImage() -> [URL] {
        guard let url = currentURL else { return [] }
        let key = url.pathExtension.lowercased()
        if let cached = openWithApplicationsCache[key] { return cached }
        let workspace = NSWorkspace.shared
        let ownID = Bundle.main.bundleIdentifier
        var seen: Set<String> = []
        var apps: [URL] = []
        let candidates = [workspace.urlForApplication(toOpen: url)].compactMap { $0 }
            + workspace.urlsForApplications(toOpen: url)
        for app in candidates {
            // 同じアプリが別の場所にもあるときは、1 つだけにする
            let id = Bundle(url: app)?.bundleIdentifier ?? app.path
            guard id != ownID, seen.insert(id).inserted else { continue }
            apps.append(app)
        }
        openWithApplicationsCache[key] = apps
        return apps
    }

    /// 表示中の画像を、指定したアプリで開く（元のファイルを開く。表示上の回転は反映しない）
    func openCurrentImage(withApplication appURL: URL) {
        guard canExport, let url = currentURL else { return }
        NSWorkspace.shared.open([url], withApplicationAt: appURL,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// 一覧にないアプリを選んで、表示中の画像を開く
    func openCurrentImageWithOtherApplication() {
        guard canExport else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let appURL = panel.url {
            openCurrentImage(withApplication: appURL)
        }
    }

    /// メニューに出すアプリの名前（「.app」は付けない）
    nonisolated static func applicationName(_ appURL: URL) -> String {
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// メニューに出すアプリのアイコン（16 ポイント）
    static func applicationIcon(_ appURL: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}

/// 「テキストの読み取り」のパネルに出す画像
struct TextRecognitionTarget: Identifiable {
    let id = UUID()
    let url: URL
    let quarterTurns: Int
}

/// 画像の中の文字を読み取る（Live Text と同じ、macOS の Vision の文字認識）
enum TextRecognizer {
    /// 読み取った文字。1 行ずつ、上から順に並べる
    static func recognize(in image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        // 使っている言語を優先し、日本語と英語も読めるようにする（Vision が対応している言語だけ）
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        var languages: [String] = []
        for language in Locale.preferredLanguages + ["ja-JP", "en-US", "zh-Hans", "zh-Hant", "ko-KR"] {
            let match = supported.first { $0 == language }
                ?? supported.first { $0.hasPrefix(String(language.prefix(2))) }
            if let match, !languages.contains(match) { languages.append(match) }
        }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        // Vision の位置は左下が原点。上の行から順に、同じ高さなら左から並べる
        let observations = (request.results ?? []).sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > min(a.boundingBox.height, b.boundingBox.height) / 2 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return observations.compactMap { $0.topCandidates(1).first?.string }
    }
}

/// 保存の画面の下に出す「形式」の選択。選び直したら、保存する種類と名前の拡張子を合わせる
@MainActor
private final class SaveFormatAccessory: NSObject {
    private weak var panel: NSSavePanel?
    private(set) var format: ExportFormat
    let view: NSView
    private let popup: NSPopUpButton

    init(panel: NSSavePanel, format: ExportFormat) {
        self.panel = panel
        self.format = format
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        self.popup = popup
        let label = NSTextField(labelWithString: String(localized: "Format:"))
        for item in ExportFormat.allCases { popup.addItem(withTitle: item.title) }
        popup.selectItem(at: ExportFormat.allCases.firstIndex(of: format) ?? 0)
        label.sizeToFit()
        popup.sizeToFit()
        let spacing: CGFloat = 8
        let margin: CGFloat = 20
        let height = max(label.frame.height, popup.frame.height) + 24
        let width = margin * 2 + label.frame.width + spacing + max(popup.frame.width, 100)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        label.frame.origin = NSPoint(x: margin, y: (height - label.frame.height) / 2)
        popup.frame = NSRect(x: margin + label.frame.width + spacing, y: (height - popup.frame.height) / 2,
                             width: max(popup.frame.width, 100), height: popup.frame.height)
        container.addSubview(label)
        container.addSubview(popup)
        view = container
        super.init()
        popup.target = self
        popup.action = #selector(formatChanged(_:))
        panel.allowedContentTypes = [format.type]
    }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard ExportFormat.allCases.indices.contains(index), let panel else { return }
        format = ExportFormat.allCases[index]
        panel.allowedContentTypes = [format.type]
        let name = (panel.nameFieldStringValue as NSString).deletingPathExtension
        panel.nameFieldStringValue = name + "." + format.fileExtension
    }
}

/// 現在の縮尺（1 = 100%）と、その最小（フィット）・最大値
@MainActor
final class ZoomState: ObservableObject {
    @Published var scale: CGFloat = 1
    @Published private(set) var minScale: CGFloat = 1
    @Published private(set) var maxScale: CGFloat = 4

    /// 使う人がズームを操作した回数（フルスクリーンの縮尺率の表示を出すきっかけ）
    @Published private(set) var userZoomCount = 0

    func noteUserZoom() {
        userZoomCount += 1
    }

    func update(scale: CGFloat, minScale: CGFloat, maxScale: CGFloat) {
        if self.scale != scale { self.scale = scale }
        if self.minScale != minScale { self.minScale = minScale }
        if self.maxScale != maxScale { self.maxScale = maxScale }
    }
}
