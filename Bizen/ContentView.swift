import AppKit
import ImageIO
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: ViewerModel

    // 左右の「前へ」「次へ」ボタンの表示状態（マウスを動かすと現れ、しばらく動かさないとフェードアウトする）
    @State private var navVisible = true
    @State private var navHovering = false
    @State private var navHideWork: DispatchWorkItem?
    /// Exif 情報のポップオーバーを表示しているか
    /// フルスクリーン表示中か（フルスクリーンでは下部のサムネイル一覧とツールバーを表示しない）
    @State private var isFullScreen = false
    /// フルスクリーンに入った直後に「Esc で戻る」案内を表示しているか
    @State private var showEscHint = false
    @State private var escHintHideWork: DispatchWorkItem?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if model.files.isEmpty {
                    placeholder
                } else {
                    ImageCanvas(url: model.currentURL,
                                modified: model.currentURL.flatMap { model.modificationDates[$0] },
                                rotation: model.currentRotation, model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // フルスクリーンのときだけ、縮尺が変わったら画面下部の中央に縮尺率を表示する
            .overlay(alignment: .bottom) {
                if isFullScreen, model.currentURL != nil {
                    ScalePopup(zoom: model.zoom)
                }
            }
            // フルスクリーンに入ったら、元の画面に戻る方法を一定時間案内する
            .overlay(alignment: .top) {
                Group {
                    if isFullScreen, showEscHint {
                        Label("Press Esc to exit full screen", systemImage: "escape")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
                            .padding(.top, 40)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.3), value: showEscHint)
            }
            // 前後の画像へ移動するボタンは、画像の左右にフローティング表示する
            .overlay {
                if model.files.count > 1 {
                    HStack {
                        SideNavButton("chevron.left", help: "Previous Image (K)",
                                      disabled: !model.canGoPrevious || model.isSlideshowRunning, onHoverChange: navHover) { model.previous() }
                        Spacer(minLength: 0)
                        SideNavButton("chevron.right", help: "Next Image (J)",
                                      disabled: !model.canGoNext || model.isSlideshowRunning, onHoverChange: navHover) { model.next() }
                    }
                    .padding(.horizontal, 16)
                    .opacity(navVisible ? 1 : 0)
                    .allowsHitTesting(navVisible)
                    .animation(.easeInOut(duration: 0.3), value: navVisible)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active: revealNav()
                case .ended: scheduleNavHide()
                }
            }

            // フルスクリーンでは、画像を画面いっぱいに表示するため下部のバーをすべて隠す
            if !isFullScreen {
                // サムネイル一覧（グリッドボタン／H キーで表示・非表示）。
                // スライドショー中は隠し、止めたら元の状態に戻す
                if model.showThumbnails, !model.files.isEmpty, !model.isSlideshowRunning {
                    Divider()
                    ThumbnailStrip(model: model)
                        .background(.bar)
                }

                // ウィンドウ下端に固定したツールバー
                Divider()
                BottomToolbar(model: model)
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        // ウィンドウ上部（タイトルバー）のツールバー
        .toolbar {
            // 左寄せ: 開く・右に回転・Exif 情報・印刷
            ToolbarItemGroup(placement: .navigation) {
                Button { model.openPanel() } label: {
                    Label("Open File", systemImage: "folder")
                }
                .help("Open File (⌘O)")

                // 回転は表示のみ。ファイルは変更しない
                Button { model.rotateRight() } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                }
                .help("Rotate Right 90° (view only)")
                .disabled(model.currentURL == nil)

                // Exif 情報は、ツールバーとは別の小さなウィンドウ（インスペクタ）で表示する。
                // ツールバーにくっつかないので、フルスクリーンでも縮尺や信号ボタンに影響しない
                Button { ExifInspector.shared.toggle(model: model) } label: {
                    Label("Exif Information", systemImage: "info.circle")
                }
                .help("Show Exif Information (⌘E)")
                .disabled(model.currentURL == nil)

                Button { model.printCurrent() } label: {
                    Label("Print", systemImage: "printer")
                }
                .help("Print (⌘P)")
                .disabled(model.currentURL == nil)
            }

            // 右端: ゴミ箱へ移動
            ToolbarItem(placement: .primaryAction) {
                Button { model.moveToTrash() } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .help("Move the Current File to the Trash")
                .disabled(model.currentURL == nil || model.isSlideshowRunning)
            }
        }
        .navigationTitle(model.currentURL?.lastPathComponent ?? "Bizen")
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { model.open(url: url) }
            }
            return true
        }
        .onOpenURL { url in model.open(url: url) }
        .background(WindowConfigurator())
        .onAppear { model.installKeyMonitor() }
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        // フルスクリーンでは上部のツールバーをふだん隠し、画面上端にマウスを動かすとメニューバーと一緒に出す
        .hidesToolbarInFullScreen()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = true
            autoHideToolbarOnMacOS14()
            showEscHintBriefly()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = false
            showEscHint = false
            // フルスクリーンを終えたら、スライドショーも終える
            model.stopSlideshow()
        }
    }

    /// 「Esc キーで元の画面に戻る」案内を 3 秒間表示する
    private func showEscHintBriefly() {
        showEscHint = true
        escHintHideWork?.cancel()
        let work = DispatchWorkItem { showEscHint = false }
        escHintHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// macOS 14 では SwiftUI の標準機能がないので、AppKit の表示オプションでツールバーを自動的に隠す
    /// （macOS 15 以降は hidesToolbarInFullScreen() が担当する）
    private func autoHideToolbarOnMacOS14() {
        if #available(macOS 15, *) { return }
        var options = NSApp.presentationOptions
        // .autoHideToolbar は .fullScreen と一緒のときだけ有効
        guard options.contains(.fullScreen), !options.contains(.autoHideToolbar) else { return }
        options.insert(.autoHideToolbar)
        options.insert(.autoHideMenuBar)
        NSApp.presentationOptions = options
    }

    /// ボタンを表示し、マウスが動かなくなって一定時間たったらフェードアウトさせる
    private func revealNav() {
        navVisible = true
        scheduleNavHide()
    }

    private func scheduleNavHide() {
        navHideWork?.cancel()
        guard !navHovering else { return }
        let work = DispatchWorkItem { if !navHovering { navVisible = false } }
        navHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// ボタンの上にマウスがある間は表示したままにする
    private func navHover(_ hovering: Bool) {
        navHovering = hovering
        if hovering {
            navHideWork?.cancel()
            navVisible = true
        } else {
            scheduleNavHide()
        }
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
            Text("Drop an image here, or press ⌘O to open one")
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// フルスクリーンで、縮尺が変わったときに画面下部の中央に出す縮尺率
///
/// 縮尺だけを見張る小さな部品にして、ズーム中に画面全体が作り直されないようにしている
private struct ScalePopup: View {
    @ObservedObject var zoom: ZoomState
    @State private var percent: Int?
    @State private var hideWork: DispatchWorkItem?

    var body: some View {
        Group {
            if let percent {
                Text(verbatim: "\(percent)%")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: percent)
        .onChange(of: zoom.scale) {
            // 縮尺率の欄と同じく、小数点以下切り捨て（1e-6 は浮動小数点誤差の補正）
            percent = Int(floor(zoom.scale * 100 + 1e-6))
            hideWork?.cancel()
            let work = DispatchWorkItem { percent = nil }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
        }
    }
}

/// 表示中の画像の Exif 情報を一覧にするパネル（ポップオーバーの中身）
/// Exif 情報のインスペクタ（「プレビュー」のインスペクタのような、浮いた小さなウィンドウ）
///
/// 通常のウィンドウでもフルスクリーンでも同じ形で表示する。開いたまま画像を切り替えると、中身もついてくる
final class ExifInspector: NSObject, NSWindowDelegate {
    static let shared = ExifInspector()
    private var panel: NSPanel?

    var isShown: Bool { panel?.isVisible == true }

    func toggle(model: ViewerModel) {
        if isShown {
            panel?.orderOut(nil)
        } else {
            show(model: model)
        }
    }

    func show(model: ViewerModel) {
        let panel = self.panel ?? makePanel(model: model)
        self.panel = panel
        if !panel.isVisible, panel.frameAutosaveName.isEmpty || !panel.setFrameUsingName(panel.frameAutosaveName) {
            placeNear(model.viewerWindow, panel: panel)
        }
        // 開いたらインスペクタにフォーカスを移す
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel(model: ViewerModel) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 360),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: true)
        panel.title = String(localized: "Exif Information")
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true          // 別のアプリに切り替えたら隠す（戻ると出てくる）
        panel.becomesKeyOnlyIfNeeded = false    // 開いたときにフォーカスを受け取れるようにする
        panel.isReleasedWhenClosed = false
        // フルスクリーンの画像のウィンドウの上にも表示できるようにする
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentMinSize = NSSize(width: 260, height: 160)
        panel.contentView = NSHostingView(rootView: ExifInspectorContent(model: model))
        panel.delegate = self
        panel.setFrameAutosaveName("BizenExifInspector")   // 位置と大きさを覚える
        return panel
    }

    /// 初めて開くときは、画像のウィンドウの右上あたりに置く
    private func placeNear(_ window: NSWindow?, panel: NSPanel) {
        guard let frame = window?.frame else { panel.center(); return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 24, y: frame.maxY - size.height - 80))
    }
}

/// インスペクタの中身。表示中の画像が変わったら、その画像の Exif 情報に切り替える
private struct ExifInspectorContent: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        ScrollView {
            if let url = model.currentURL {
                ExifPanel(url: url)
            } else {
                Text("No Exif information")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(24)
            }
        }
    }
}

private struct ExifPanel: View {
    let url: URL
    @State private var rows: [ExifRow]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exif Information")
                .font(.headline)
            Text(verbatim: url.lastPathComponent)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Divider()

            if let rows {
                if rows.isEmpty {
                    Text("No Exif information")
                        .foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(rows.indices, id: \.self) { i in
                            GridRow {
                                Text(rows[i].label)
                                    .foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(verbatim: rows[i].value)
                                    .textSelection(.enabled)   // 値はコピーできる
                            }
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(minWidth: 280, alignment: .leading)
        .task(id: url) { rows = await ExifRow.load(url) }
    }
}

private struct ExifRow {
    let label: LocalizedStringKey
    let value: String

    static func load(_ url: URL) async -> [ExifRow] {
        await Task.detached(priority: .userInitiated) { read(url) }.value
    }

    private static func read(_ url: URL) -> [ExifRow] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [] }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]

        var rows: [ExifRow] = []
        func add(_ label: LocalizedStringKey, _ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            rows.append(ExifRow(label: label, value: value))
        }

        add("Camera Maker", tiff[kCGImagePropertyTIFFMake] as? String)
        add("Camera Model", tiff[kCGImagePropertyTIFFModel] as? String)
        add("Lens", (exif[kCGImagePropertyExifLensModel] as? String) ?? (aux[kCGImagePropertyExifAuxLensModel] as? String))
        add("Date Taken", dateTaken(exif[kCGImagePropertyExifDateTimeOriginal] as? String
                                    ?? tiff[kCGImagePropertyTIFFDateTime] as? String))
        add("Exposure Time", (exif[kCGImagePropertyExifExposureTime] as? Double).map(exposure))
        add("F-Number", (exif[kCGImagePropertyExifFNumber] as? Double).map { "f/" + number($0, digits: 1) })
        add("ISO", (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map { "ISO \($0)" })
        add("Focal Length", (exif[kCGImagePropertyExifFocalLength] as? Double).map { number($0, digits: 1) + " mm" })
        if let flash = exif[kCGImagePropertyExifFlash] as? Int {
            // ビット 0 が 1 ならフラッシュが発光した
            add("Flash", flash & 1 == 1 ? String(localized: "Fired") : String(localized: "Did not fire"))
        }
        add("Software", tiff[kCGImagePropertyTIFFSoftware] as? String)
        add("Location", location(gps))
        if let altitude = gps[kCGImagePropertyGPSAltitude] as? Double {
            let below = (gps[kCGImagePropertyGPSAltitudeRef] as? Int) == 1   // 1 = 海面より下
            add("Altitude", number(below ? -altitude : altitude, digits: 1) + " m")
        }
        return rows
    }

    /// "2024:05:01 12:34:56" 形式の日時を、システムの言語に合わせた表記にする
    private static func dateTaken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = parser.date(from: raw) else { return raw }
        return date.formatted(date: .long, time: .standard)
    }

    /// 1 秒未満は「1/250 s」のような分数で表す
    private static func exposure(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds < 1 { return "1/\(Int((1 / seconds).rounded())) s" }
        return number(seconds, digits: 1) + " s"
    }

    private static func location(_ gps: [CFString: Any]) -> String? {
        guard let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String ?? "N"
        let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String ?? "E"
        return String(format: "%.5f° %@, %.5f° %@", lat, latRef, lon, lonRef)
    }

    /// 小数点以下の不要な 0 を省いた数値（例: 2.0 → "2"、2.80 → "2.8"）
    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)))
    }
}

private extension View {
    /// フルスクリーンのとき、タイトルバーのツールバーをメニューバーと一緒に出し入れする（macOS 15 以降）
    @ViewBuilder
    func hidesToolbarInFullScreen() -> some View {
        if #available(macOS 15, *) {
            self.windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }
}

/// ウィンドウ下端に固定するツールバー
private struct BottomToolbar: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        let noImage = model.currentURL == nil
        HStack(spacing: 4) {
            // 左端: サムネイル一覧・スライドショー ｜ 画像の種類・実際のサイズ
            BarButton(model.showThumbnails ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                      help: "Toggle Thumbnails (H)", disabled: model.files.isEmpty || model.isSlideshowRunning) { model.toggleThumbnails() }
            BarButton(model.isSlideshowRunning ? "pause.rectangle" : "play.rectangle",
                      help: model.isSlideshowRunning ? "Stop Slideshow (Esc)" : "Start Slideshow (Full Screen)",
                      disabled: model.files.count < 2) { model.toggleSlideshow() }

            if let url = model.currentURL {
                BarDivider()
                ImageInfoLabel(url: url, modified: model.modificationDates[url])
            }

            Spacer(minLength: 16)

            // 右端: 等倍表示・縮尺率のプルダウン・ズームスライダー
            Group {
                BarButton("1.magnifyingglass", help: "Actual Size (1:1)") { model.actualSize() }
                ZoomLevelMenu(model: model, zoom: model.zoom)
                ZoomSlider(model: model, zoom: model.zoom)
            }
            .disabled(noImage)
            .opacity(noImage ? 0.35 : 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .contentShape(Rectangle())   // バーの上のクリックやダブルクリックが画像に届かないようにする
    }
}

/// 現在の縮尺率を表示し、プルダウンで縮尺率を選べる欄
private struct ZoomLevelMenu: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState
    private static let presets = [10, 25, 50, 75, 100, 150, 200, 300, 400]

    /// 縮尺ポップアップと同じく、小数点以下切り捨て（1e-6 は浮動小数点誤差の補正）
    private var percent: Int { Int(floor(zoom.scale * 100 + 1e-6)) }

    var body: some View {
        Menu {
            Button("Fit to Window") { model.resetZoom() }
            Divider()
            ForEach(Self.presets, id: \.self) { p in
                let scale = CGFloat(p) / 100
                Button {
                    model.setZoomScale(scale)
                } label: {
                    // 現在の縮尺に一致する項目にはチェックを付ける
                    if p == percent {
                        Label { Text(verbatim: "\(p)%") } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: "\(p)%")
                    }
                }
                // フィット表示より小さい縮尺と、最大を超える縮尺は選べない
                .disabled(scale < zoom.minScale - 1e-6 || scale > zoom.maxScale + 1e-6)
            }
        } label: {
            Text(verbatim: "\(percent)%")
                .font(.system(size: 12).monospacedDigit())
                .frame(minWidth: 44, alignment: .trailing)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Zoom Level")
        .accessibilityLabel("Zoom Level")
    }
}

/// 縮尺を変える横向きのスライダー
///
/// 左端がフィット表示、右端が最大（400%）。拡大と縮小の手応えが揃うよう、値は対数で扱う
private struct ZoomSlider: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState

    var body: some View {
        let lower = log(zoom.minScale)
        let upper = log(max(zoom.maxScale, zoom.minScale * 1.0001))
        let value = Binding<CGFloat>(
            get: { min(max(log(zoom.scale), lower), upper) },
            set: { model.setZoomScale(exp($0)) }
        )
        HStack(spacing: 6) {
            Image(systemName: "minus.magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Slider(value: value, in: lower...upper)
                .controlSize(.small)
                .frame(width: 160)
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .help("Zoom")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Zoom")
    }
}

/// 表示中の画像の種類・実際のサイズ（ピクセル数）・ファイルのディスク容量
private struct ImageInfoLabel: View {
    let url: URL
    /// 上書きされて更新日時が変わったら、情報を読み直す
    let modified: Date?
    @State private var info: ImageInfo?

    var body: some View {
        HStack(spacing: 12) {
            if let info {
                Text(info.kind)
                    .help(info.kind)
                if let size = info.pixelSize {
                    HStack(spacing: 4) {
                        Image(systemName: "photo")
                        Text(verbatim: "\(size.width) × \(size.height)")
                            .monospacedDigit()
                    }
                    .help("Dimensions")
                }
                if let bytes = info.fileSize {
                    HStack(spacing: 4) {
                        Image(systemName: "internaldrive")
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .monospacedDigit()
                    }
                    .help("File Size")
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .task(id: ThumbnailKey(url: url, modified: modified)) { info = await ImageInfo.load(url) }
    }
}

private struct ImageInfo {
    /// Finder の「種類」と同じ表記（例: PNG イメージ）。システムの言語に合わせて表示される
    let kind: String
    /// ファイルの容量（バイト）。Finder と同じく 1000 バイト = 1 KB の表記で表示する
    let fileSize: Int64?
    let pixelSize: (width: Int, height: Int)?

    static func load(_ url: URL) async -> ImageInfo {
        await Task.detached(priority: .utility) {
            // URL は読み取った値を覚えているので、上書き後の容量を読むために読み直す
            var url = url
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey])
            let kind = values?.localizedTypeDescription ?? url.pathExtension.uppercased()
            let fileSize = values?.fileSize.map(Int64.init)
            return ImageInfo(kind: kind, fileSize: fileSize, pixelSize: pixelSize(of: url))
        }.value
    }

    private static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           // ICO・ICNS は、入っている中でいちばん大きい画像のピクセル数を表示する
           let props = CGImageSourceCopyPropertiesAtIndex(
               source, Thumbnailer.largestImageIndex(of: source, url: url), nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int {
            // EXIF の向きが 90° 回転（5〜8）なら、見た目どおりに幅と高さを入れ替える
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            return (5...8).contains(orientation) ? (h, w) : (w, h)
        }
        // SVG など ImageIO で扱えない形式
        if let image = NSImage(contentsOf: url) {
            if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                return (rep.pixelsWide, rep.pixelsHigh)
            }
            return (Int(image.size.width.rounded()), Int(image.size.height.rounded()))
        }
        return nil
    }
}

private struct BarDivider: View {
    var body: some View {
        Divider().frame(height: 18).padding(.horizontal, 6)
    }
}

private struct BarButton: View {
    let systemImage: String
    let help: LocalizedStringKey
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, help: LocalizedStringKey, disabled: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 28)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(hovering && !disabled ? 0.14 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 画像の左右に浮かべる「前へ」「次へ」ボタン
private struct SideNavButton: View {
    let systemImage: String
    let help: LocalizedStringKey
    /// 端の画像で進めない向きのボタンと、スライドショー中は true（非表示にする）
    let disabled: Bool
    let onHoverChange: (Bool) -> Void
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, help: LocalizedStringKey, disabled: Bool = false,
         onHoverChange: @escaping (Bool) -> Void = { _ in }, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
        self.disabled = disabled
        self.onHoverChange = onHoverChange
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                .contentShape(Circle())   // ボタン上のクリックやドラッグが画像に届かないようにする
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0 : (hovering ? 1 : 0.6))
        .allowsHitTesting(!disabled)
        .scaleEffect(hovering && !disabled ? 1.06 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: disabled)
        .onHover { hovering = $0; onHoverChange($0) }
        // ポインターが乗ったまま非表示になったら、乗っていない扱いに戻す（他のボタンのフェードが止まらないように）
        .onChange(of: disabled) {
            if disabled, hovering {
                hovering = false
                onHoverChange(false)
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// ウィンドウの位置とサイズを記憶・復元する
///
/// SwiftUI の Window シーンは生成直後に defaultSize を適用するため、
/// NSWindow の frame autosave だけだと復元した値が上書きされ、
/// 保存値までそのサイズに更新されてしまう。そこで保存と復元を自前で行い、
/// 復元が落ち着くまでは保存しない。
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObserverView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowObserverView: NSView {
        private static let key = "BizenWindowFrame"
        private var canSave = false
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observers.isEmpty else { return }
            ViewerModel.shared.viewerWindow = window
            window.contentMinSize = NSSize(width: 960, height: 640)
            // フルスクリーンのまま起動しないよう、macOS によるウィンドウの状態の復元（フルスクリーンを含む）を使わない。
            // 位置とサイズは、下の saveFrame / restoreFrame で自前で覚えている
            window.isRestorable = false
            // それでもフルスクリーンで開いた場合は、すぐに通常のウィンドウに戻す
            DispatchQueue.main.async { [weak window] in
                if let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }

            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.willCloseNotification
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.saveFrame()
                })
            }
            observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                self?.saveFrame()
            })

            // SwiftUI の初期サイズ適用より後に復元し、その後で保存を有効にする
            DispatchQueue.main.async { [weak self] in self?.restoreFrame() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.restoreFrame() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.canSave = true }
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        private func saveFrame() {
            guard canSave, let window, !window.styleMask.contains(.fullScreen) else { return }
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.key)
        }

        private func restoreFrame() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let saved = UserDefaults.standard.string(forKey: Self.key) else { return }
            var rect = NSRectFromString(saved)
            // 外したモニターなどで画面外になった場合は復元しない
            guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) else { return }
            // 以前の保存値が最小サイズ（960×640）より小さい場合は、上端を保ったまま引き上げる
            let minSize = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 960, height: 640)).size
            if rect.width < minSize.width { rect.size.width = minSize.width }
            if rect.height < minSize.height {
                rect.origin.y -= minSize.height - rect.height
                rect.size.height = minSize.height
            }
            if window.frame != rect {
                window.setFrame(rect, display: true)
            }
        }
    }
}
