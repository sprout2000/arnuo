import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// フォルダの一覧。名前順の対応画像と、それぞれの更新日時・ファイル ID
struct FolderListing: Sendable {
    let files: [URL]
    let dates: [URL: Date]
    /// ファイル ID（名前を変えても変わらない番号）。名前を変えたファイルを、同じ画像として見分けるのに使う
    var identifiers: [URL: UInt64] = [:]
}

/// 画面の状態を持つモデル。画面（SwiftUI・AppKit）からしか使わないので、メインアクターに置く
@MainActor
final class ViewerModel: ObservableObject {
    static let shared = ViewerModel()

    nonisolated static let supportedExtensions: Set<String> = Set([
        "gif", "jpg", "jpeg", "jxl", "png", "svg", "ico", "icns", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp",
        // JPEG 2000・Photoshop・TGA
        "jp2", "j2k", "jpf", "jpx", "psd", "tga"
    ]).union(alternateExtensions).union(rawExtensions)

    /// 対応している形式の、別の拡張子。中身は JPEG（jfif・jpe）、APNG（apng）、
    /// HEIC と AVIF の連続した画像（heics・avifs）で、今の読み込みと再生の仕組みでそのまま扱える
    nonisolated static let alternateExtensions: Set<String> = ["jfif", "jpe", "apng", "heics", "avifs"]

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
        + ["public.avif", "public.jpeg-xl", "public.jpeg-2000", "com.adobe.photoshop-image", "com.truevision.tga-image",
           "public.heics", "public.avis"]
            .compactMap { UTType($0) }
        // 別の拡張子は、macOS が決めた種類が上のどれにも当てはまらないことがあるので、拡張子からも作る
        + alternateExtensions.sorted().compactMap { UTType(filenameExtension: $0) }

    /// 一覧の画像（名前順）。書き換えるのは ViewerModel とその拡張だけ（フォルダの扱いは ViewerModel+Folder.swift）
    @Published var files: [URL] = [] {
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
    @Published var modificationDates: [URL: Date] = [:]
    @Published var index: Int? {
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
    @Published var editSession: EditSession?
    /// 「プログラムから開く」に並べるアプリ（拡張子ごと。メニューを描くたびに探さないよう、少しの間だけ覚えておく）
    var openWithApplicationsCache: [String: (apps: [URL], date: Date)] = [:]
    /// 画像ごとの表示上の回転（90° 単位）。ファイルそのものは変更しない
    @Published var rotations: [URL: Int] = [:] {
        didSet { prepareShareFile() }
    }
    /// スライドショーの実行中か
    @Published private(set) var isSlideshowRunning = false
    private var slideshowTimer: Timer?
    /// スライドショーで次の画像へ進むまでの秒数（「設定」で変更できる）
    nonisolated static let slideshowIntervalKey = "ArnuoSlideshowInterval"
    /// 前の版の設定「画像を切り替えるときにスライドする」の保存名。
    /// いまは TransitionStyle（なし・スライド・クロスフェード）で選ぶ。前の版でオンにしていたら、スライドとして引き継ぐ
    nonisolated static let slideTransitionKey = "ArnuoSlideTransition"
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
    var folderWatcher: DispatchSourceFileSystemObject?
    var watchedFolder: URL?
    /// 見張っているフォルダのファイル記述子。フォルダの名前が変わったり移動されたりしても、
    /// 同じフォルダを指し続けるので、ここから新しい場所を調べられる
    var watchedFolderFD: Int32?
    var refreshWork: DispatchWorkItem?
    /// フォルダの読み直しの番号。新しく読み直したり、画像を開き直したりしたら、前の結果は使わない
    var refreshGeneration = 0
    /// 中身を確かめて、読める画像だったファイルと、確かめたときの更新日時
    var validatedFiles: [URL: Date] = [:]
    /// 読めなかった・ゴミ箱に移せなかったなどで一覧から外したファイルと、外したときの更新日時。
    /// フォルダを読み直しても一覧に戻さない（上書きされて更新日時が変わったら、また対象にする）
    var rejectedFiles: [URL: Date] = [:]
    /// 一覧の画像のファイル ID。フォルダを読み直したときに、名前を変えたファイルを見分けるのに使う
    var fileIdentifiers: [URL: UInt64] = [:]
    /// フォルダを開き直すなどで古くなった裏の確認を打ち切るための番号
    var validationGeneration = 0
    var keyMonitor: Any?
    /// いま処理しているキーが、押し続けによる繰り返しか（そのときは切り替えのアニメーションをしない）
    var isNavigationKeyRepeat = false

    /// 比較する画像として選んだもの（サムネイルのチェックボックス）。選んだ順に持つ（並べて表示する順は compareURLs）。
    /// 表示中の画像は、ほかの画像を選んだときに自動で入るので、選んでいるときは必ず 2 枚以上ある
    @Published var compareSelection: [URL] = []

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

        // 見張りが頼んだ読み直しの途中なら、その結果は使わない（ここで新しく読むので）
        refreshGeneration += 1
        let listing = Self.listFolder(folder)
        var list = (listing?.files ?? []).filter { rejectedFiles[$0] == nil }
        var dates = listing?.dates ?? [:]
        var i = list.firstIndex { $0.lastPathComponent == name }
        if i == nil {
            // サンドボックス等でフォルダを列挙できない場合は単独で表示
            list.append(url)
            i = list.count - 1
            dates.merge(Self.modificationDates(of: [url])) { _, new in new }
        }
        files = list
        let listed = Set(list)
        fileIdentifiers = listing?.identifiers ?? [:]
        modificationDates = dates.filter { listed.contains($0.key) }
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

    nonisolated static func modificationDates(of urls: [URL]) -> [URL: Date] {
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
        showWarning(String(localized: "“\(url.lastPathComponent)” can’t be opened because it’s a hidden file."))
    }

    /// 「OK」だけの警告を出す。
    /// - Parameter asSheet: true なら、画像のウィンドウにシートで出す（ウィンドウがないときや、
    ///   ほかのシートが出ているときはダイアログ）。false なら、いつもダイアログで出す
    func showWarning(_ message: String, informativeText: String? = nil, asSheet: Bool = true) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        if let informativeText { alert.informativeText = informativeText }
        alert.addButton(withTitle: String(localized: "OK"))
        if asSheet, let window = alertWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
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
    var isRightToLeft: Bool {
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
        // フォルダの中身が減った直後など、番号が一覧の範囲を外れていることがある
        guard let index, files.indices.contains(index), files.count > 1 else { return [] }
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
    var lastStepDirection = 1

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
    nonisolated static let skipTrashConfirmationKey = "ArnuoSkipTrashConfirmation"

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
        showWarning(String(localized: "“\(url.lastPathComponent)” couldn’t be moved to the Trash."),
                    informativeText: error.localizedDescription
                        + "\n\n" + String(localized: "The image has been removed from the list. The file itself was not changed."))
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArnuoShare", isDirectory: true)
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
    /// - Parameter quarterTurns: Arnuo の中で右に回した回数（1〜3）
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
        guard let rotated = decodedImage(at: url, quarterTurns: turns, maxPixel: nil),   // EXIF の向きも反映する
              let data = encode(rotated, type: .png) else { return nil }
        let destinationURL = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("png")
        return (try? data.write(to: destinationURL)) != nil ? destinationURL : nil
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
        guard let context = image.makeBitmapContext(width: newWidth, height: newHeight) else { return nil }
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
    func pan(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let canvas else { return false }
        canvas.pan(dx: dx, dy: dy)
        return true
    }

    // MARK: - Exif のポップオーバー

    /// Exif のポップオーバーを開いているか（開いている間は、キー操作を変える）
    var isExifShown = false
    /// Exif のポップオーバーを閉じるよう、下部ツールバーに頼む（値が変わったら閉じる）
    @Published var exifCloseRequest = 0

    /// 下部ツールバーから、Exif のポップオーバーを開いた・閉じたことを知らせてもらう
    func exifShownChanged(_ shown: Bool) {
        isExifShown = shown
    }

}
