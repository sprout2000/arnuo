import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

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

// 名前を付けて保存・画像のサイズ変更・画像をコピー・壁紙に設定・ほかのアプリで開く
extension ViewerModel {
    /// 名前を付けて保存・サイズ変更・ほかのアプリで開くを使えるか
    /// （比較表示中やスライドショー中は、どの画像が対象かがはっきりしないので使えない）
    var canExport: Bool {
        currentURL != nil && !isComparing && !isSlideshowRunning && !isEditing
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
    ///   - started: 保存先が決まり、書き出しを始めるときに呼ぶ
    ///   - completion: 書き出しが終わったときに呼ぶ（保存できたか）
    func presentSavePanel(for url: URL, size: (width: Int, height: Int)?, suffix: String? = nil,
                                  preferredFormat: ExportFormat? = nil,
                                  started: (() -> Void)? = nil,
                                  export: @escaping @Sendable (URL, ExportFormat) -> Bool,
                                  completion: ((Bool) -> Void)? = nil) {
        let panel = NSSavePanel()
        let accessory = SaveFormatAccessory(panel: panel, format: preferredFormat ?? ExportFormat.matching(url))
        panel.accessoryView = accessory.view
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = Self.exportFileName(for: url, format: accessory.format, size: size, suffix: suffix)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let format = accessory.format
        started?()
        Task { [weak self] in
            let saved = await Task.detached(priority: .userInitiated) { export(destination, format) }.value
            completion?(saved)
            if !saved { self?.showSaveFailedAlert(for: destination) }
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
            size = decoded.size.integerPixelSize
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

    /// 壁紙にするファイル。いつも folder にコピーを作り、それを使う
    /// （元のファイルを使うと、あとで写真を動かしたり消したりしたときに、壁紙が消えてしまうため）。
    /// macOS がそのまま使える形式で、回していなければファイルをそのままコピーし、
    /// それ以外は向きを反映した HEIC にする。前に作ったものは、新しい順に keepCount 個まで残す
    /// （別のデスクトップ〈操作スペース〉で、まだ使っているかもしれないため）
    nonisolated static func desktopPictureFile(for url: URL, quarterTurns: Int, folder: URL,
                                               keepCount: Int = desktopPictureKeepCount) -> URL? {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let usable: [UTType] = [.jpeg, .png, .heic, .heif, .tiff]
        let copiesAsIs = quarterTurns == 0
            && UTType(filenameExtension: url.pathExtension).map { type in usable.contains { type.conforms(to: $0) } } == true
        // 名前を毎回変える（同じ名前だと、macOS が前の壁紙を使い続けることがある）
        let fileExtension = copiesAsIs ? url.pathExtension.lowercased() : "heic"
        let name = url.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString.prefix(8) + "." + fileExtension
        let destination = folder.appendingPathComponent(name)
        if copiesAsIs {
            do {
                try fileManager.copyItem(at: url, to: destination)
            } catch {
                return nil
            }
        } else {
            guard exportImage(from: url, quarterTurns: quarterTurns, maxPixel: nil, to: destination, format: .heic)
            else { return nil }
        }
        // コピーは元のファイルの日時を引き継ぐので、作った時刻にそろえる（古いものを見分けるため）
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
        removeOldDesktopPictures(in: folder, keeping: destination, keepCount: keepCount)
        return destination
    }

    /// 壁紙のコピーを、新しいものから何枚まで残すか
    nonisolated static let desktopPictureKeepCount = 5

    /// 壁紙のコピーを、新しい順に keepCount 個だけ残して消す（いま作ったものは必ず残す）
    nonisolated static func removeOldDesktopPictures(in folder: URL, keeping current: URL, keepCount: Int) {
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles)) ?? []
        func date(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let older = files.filter { $0.lastPathComponent != current.lastPathComponent }
            .sorted { date($0) > date($1) }
        for file in older.dropFirst(max(keepCount - 1, 0)) {
            try? fileManager.removeItem(at: file)
        }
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
    /// アプリを入れたり、いつも使うアプリを変えたりしたら反映されるよう、覚えておくのは少しの間だけにする
    /// - Parameter now: いまの時刻（テストで時間を進めるため）
    func applicationsForCurrentImage(now: Date = Date()) -> [URL] {
        guard let url = currentURL else { return [] }
        let key = url.pathExtension.lowercased()
        if let cached = openWithApplicationsCache[key],
           now.timeIntervalSince(cached.date) < Self.openWithCacheLifetime {
            return cached.apps
        }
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
        openWithApplicationsCache[key] = (apps, now)
        return apps
    }

    /// 「プログラムから開く」のアプリを覚えておく時間（秒）
    nonisolated static let openWithCacheLifetime: TimeInterval = 5

    /// 表示中の画像を、指定したアプリで開く（元のファイルを開く。表示上の回転は反映しない）
    func openCurrentImage(withApplication appURL: URL) {
        guard canExport, let url = currentURL else { return }
        NSWorkspace.shared.open([url], withApplicationAt: appURL,
                                configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    /// Finder の場所（「プログラムから開く」に出す）
    nonisolated static var finderURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
    }

    /// 表示中の画像のファイルを、Finder で選んだ状態で表示する
    func revealCurrentImageInFinder() {
        guard canExport, let url = currentURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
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
