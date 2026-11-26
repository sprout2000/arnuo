import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: ViewerModel

    // 左右の「前へ」「次へ」ボタンの表示状態（マウスを動かすと現れ、しばらく動かさないとフェードアウトする）
    @State private var navVisible = true
    @State private var navHovering = false
    @State private var navHideWork: DispatchWorkItem?
    /// フルスクリーン表示中か。フルスクリーンでは、サムネイルバーと下部ツールバーを画像の上に重ねて表示する
    @State private var isFullScreen = false
    /// フルスクリーンで、画面の下端にマウスを動かしたときに出す下部ツールバーを表示しているか
    @State private var fullScreenToolbarShown = false
    /// フルスクリーンの下部ツールバーの上にマウスがあるか（ある間は隠さない）
    @State private var fullScreenToolbarHovering = false
    /// フルスクリーンの下部ツールバーから Exif 情報の吹き出しを開いているか（開いている間は隠さない）
    @State private var fullScreenExifShown = false
    @State private var fullScreenToolbarHideWork: DispatchWorkItem?
    /// マウスが離れてから、フルスクリーンの下部ツールバーを隠すまでの秒数
    private static let fullScreenToolbarHideDelay: TimeInterval = 2

    /// フルスクリーンで、サムネイルバーを表示しているか
    private var fullScreenThumbnailsShown: Bool {
        isFullScreen && model.showThumbnails && !model.files.isEmpty && !model.isSlideshowRunning
    }
    /// フルスクリーンに入った直後に「Esc で戻る」案内を表示しているか
    @State private var showEscHint = false
    @State private var escHintHideWork: DispatchWorkItem?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if model.files.isEmpty {
                    placeholder
                } else if model.isComparing {
                    // 比較表示: 選んだ画像を並べる（フルスクリーンのサムネイルバーの下には潜らせない）
                    CompareView(model: model)
                        .padding(.bottom, fullScreenThumbnailsShown ? ThumbnailStrip.height + 1 : 0)
                } else {
                    ImageCanvas(url: model.currentURL,
                                modified: model.currentURL.flatMap { model.modificationDates[$0] },
                                rotation: model.currentRotation,
                                // フルスクリーンでサムネイルバーを出しているときは、その上の領域に画像を合わせる
                                // （一時的に出る下部ツールバーは含めない）
                                bottomInset: fullScreenThumbnailsShown ? ThumbnailStrip.height + 1 : 0,
                                zoomLocked: model.isSlideshowRunning,
                                model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // フルスクリーンのときだけ、ズームを操作したら画面下部の中央に縮尺率を表示する（スライドショー中は出さない）
            .overlay(alignment: .bottom) {
                if isFullScreen, model.currentURL != nil, !model.isSlideshowRunning {
                    ScalePopup(zoom: model.zoom)
                        // サムネイルバーや下部ツールバーが出ているときは、その上に出す
                        .padding(.bottom, (fullScreenThumbnailsShown ? ThumbnailStrip.height : 0)
                                 + (fullScreenToolbarShown ? 40 : 0))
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
            // （右から左に書く言語では左右が入れ替わる。矢印も向きが変わる chevron.backward / forward を使う）
            .overlay {
                if model.files.count > 1, !model.isComparing {
                    HStack {
                        SideNavButton("chevron.backward", help: "Previous Image (K)",
                                      disabled: !model.canGoPrevious || model.isSlideshowRunning, onHoverChange: navHover) { model.previous() }
                        Spacer(minLength: 0)
                        SideNavButton("chevron.forward", help: "Next Image (J)",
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

            // 通常のウィンドウでは、サムネイル一覧と下部ツールバーを画像の下に並べる
            // （フルスクリーンでは、下の overlay で画像の上に重ねて表示する）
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
        // フルスクリーン: 上からサムネイルバー、下部ツールバーの順に、画像の上に重ねて表示する。
        // 画像の領域の大きさは変わらないので、縮尺率は変わらない
        .overlay(alignment: .bottom) {
            if isFullScreen {
                ZStack(alignment: .bottom) {
                    fullScreenBottomBars
                    fullScreenBottomEdge
                }
            }
        }
        // 編集画面: ふだんの表示の上に重ねる（閉じると、元の表示のまま戻る）
        .overlay {
            if let session = model.editSession {
                EditView(model: model, session: session)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        // ウィンドウ上部（タイトルバー）のツールバー
        .toolbar {
            // 左寄せ: 開く・右に回転・共有・印刷・編集・そのほか
            ToolbarItemGroup(placement: .navigation) {
                Button { model.openPanel() } label: {
                    Label("Open File", systemImage: "folder")
                }
                .help("Open File (⌘O)")
                .disabled(model.isEditing)

                // 回転は表示のみ。ファイルは変更しない
                Button { model.rotateRight() } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                }
                .help("Rotate Right 90° (view only)")
                .disabled(model.currentURL == nil || model.isComparing || model.isEditing)

                // macOS 標準の共有メニュー（メール・メッセージ・AirDrop など）。表示中の画像を共有する。
                // 回して見ているときは、回した向きのコピーを共有する（用意ができるまでは無効）。
                // 画像がないときも同じボタンを置いたまま無効にする（ボタンの並びが変わらないように）
                ShareLink(items: model.shareURL.map { [$0] } ?? []) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .help("Share the Current Image")
                .disabled(model.shareURL == nil || model.isEditing)

                Button { model.printCurrent() } label: {
                    Label("Print", systemImage: "printer")
                }
                .help("Print (⌘P)")
                .disabled(model.currentURL == nil || model.isComparing || model.isEditing)

                Button { model.startEditing() } label: {
                    Label("Edit", systemImage: "slider.horizontal.3")
                }
                .help("Edit Image (⌘E)")
                .disabled(!model.canExport)

                // そのほかの操作: 名前を付けて保存・画像のサイズ変更・ほかのアプリで開く
                Menu {
                    ExportMenuItems(model: model)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More")
                .disabled(!model.canExport)
            }

            // 右端: ゴミ箱へ移動
            ToolbarItem(placement: .primaryAction) {
                Button { model.moveToTrash() } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .help("Move the Current File to the Trash")
                .disabled(model.currentURL == nil || model.isSlideshowRunning || model.isComparing || model.isEditing)
            }
        }
        // 比較表示中は、並べている画像の枚数を出す
        .navigationTitle(model.isComparing
                         ? String(localized: "\(model.compareURLs.count) Images Selected")
                         : model.currentURL?.lastPathComponent ?? "Bizen")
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
        .sheet(isPresented: $model.showResize) { ResizeView(model: model) }
        .sheet(item: $model.textRecognitionTarget) { target in
            TextRecognitionView(target: target)
        }
        // フルスクリーンでは上部のツールバーをふだん隠し、画面上端にマウスを動かすとメニューバーと一緒に出す
        .hidesToolbarInFullScreen()
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = true
            hideFullScreenToolbar()
            autoHideToolbarOnMacOS14()
            showEscHintBriefly()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = false
            hideFullScreenToolbar()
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

    // MARK: - フルスクリーンの下部のバー

    private var fullScreenBottomBars: some View {
        VStack(spacing: 0) {
            if fullScreenThumbnailsShown {
                Divider()
                ThumbnailStrip(model: model)
                    .background(.bar)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if fullScreenToolbarShown {
                Divider()
                BottomToolbar(model: model, isFullScreen: true, onExifShownChange: { shown in
                    fullScreenExifShown = shown
                    if !shown { scheduleFullScreenToolbarHide() }
                })
                .onHover { hovering in
                    fullScreenToolbarHovering = hovering
                    if hovering {
                        fullScreenToolbarHideWork?.cancel()
                    } else {
                        scheduleFullScreenToolbarHide()
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: fullScreenToolbarShown)
        .animation(.easeInOut(duration: 0.2), value: fullScreenThumbnailsShown)
        // サムネイルボタン（または H キー）でサムネイルバーを出し入れしたら、下部ツールバーは隠す
        .onChange(of: model.showThumbnails) { hideFullScreenToolbar() }
    }

    /// 下部ツールバーを出す、画面の下端からの範囲（pt）。
    /// サムネイルバーを出しているときは、スクロールバー（下から 11pt）を操作できるよう狭くする
    private static let bottomEdgeHeight: CGFloat = 16
    private static let bottomEdgeHeightOverThumbnails: CGFloat = 4

    /// 画面の下端の近くにマウスが来たら、下部ツールバーを出す。
    /// サムネイルバーの上でマウスを動かしただけでは出さない（選ぼうとしたサムネイルがずれないように）
    @ViewBuilder
    private var fullScreenBottomEdge: some View {
        if !fullScreenToolbarShown {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: fullScreenThumbnailsShown ? Self.bottomEdgeHeightOverThumbnails : Self.bottomEdgeHeight)
                .contentShape(Rectangle())
                .onHover { if $0 { showFullScreenToolbar() } }
        }
    }

    private func showFullScreenToolbar() {
        fullScreenToolbarShown = true
        scheduleFullScreenToolbarHide()
    }

    /// マウスがツールバーの上になく、Exif 情報も開いていなければ、一定時間後に隠す
    private func scheduleFullScreenToolbarHide() {
        fullScreenToolbarHideWork?.cancel()
        let work = DispatchWorkItem {
            if !fullScreenToolbarHovering, !fullScreenExifShown { fullScreenToolbarShown = false }
        }
        fullScreenToolbarHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fullScreenToolbarHideDelay, execute: work)
    }

    private func hideFullScreenToolbar() {
        fullScreenToolbarHideWork?.cancel()
        fullScreenToolbarShown = false
        fullScreenToolbarHovering = false
        fullScreenExifShown = false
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
        // ズームを操作したら出す（それ以上拡大・縮小できないときも出す）。
        // 縮尺が変わっただけ（画像の切り替え・ウィンドウの大きさの変化）では出さない
        .onChange(of: zoom.userZoomCount) { show() }
        // 出ている間は、ズームのアニメーションに合わせて数字を更新し、消えるまでの時間を延ばす
        .onChange(of: zoom.scale) {
            if percent != nil { show() }
        }
    }

    private func show() {
        // 縮尺率の欄と同じく、小数点以下切り捨て（1e-6 は浮動小数点誤差の補正）
        percent = Int(floor(zoom.scale * 100 + 1e-6))
        hideWork?.cancel()
        let work = DispatchWorkItem { percent = nil }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

/// 表示中の画像の Exif 情報を一覧にするパネル（ポップオーバーの中身）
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

/// （テストから使えるよう internal にしている）
/// （作ったあとは変えないので、スレッドをまたいで渡してよい）
struct ExifRow: @unchecked Sendable {
    let label: LocalizedStringKey
    let value: String

    static func load(_ url: URL) async -> [ExifRow] {
        // ImageIO の内部の処理（.default）を待つことがあるので、優先度の逆転にならないよう同じ優先度（.medium）にする
        await Task.detached(priority: .medium) { read(url) }.value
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
    static func exposure(_ seconds: Double) -> String {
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
    static func number(_ value: Double, digits: Int) -> String {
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
    /// フルスクリーン中か（右端のフルスクリーンのボタンのアイコンを切り替える）
    var isFullScreen = false
    /// Exif 情報の吹き出しを開いた・閉じたときに呼ばれる（フルスクリーンで、開いている間はツールバーを隠さないため）
    var onExifShownChange: ((Bool) -> Void)? = nil
    /// Exif 情報の吹き出し（ポップオーバー）を表示しているか
    @State private var showExif = false
    /// ツールバーの幅（情報欄が中央のボタンに重ならないよう、使える幅を計算するのに使う）
    @State private var barWidth: CGFloat = 0

    /// 左端からの、情報欄より手前の部分の幅（余白 8 ＋ ボタン 34 × 2 ＋ 間隔 ＋ 仕切り線）
    private static let leadingFixedWidth: CGFloat = 8 + 34 + 4 + 34 + 4 + 13 + 4
    /// 中央のボタンの幅の半分と、ボタンとの間の余白
    private static let centerClearance: CGFloat = 17 + 12

    /// 情報欄に使える幅。ツールバーの真ん中から、ボタンの分と左側の部分を引いた残り
    private var infoMaxWidth: CGFloat {
        max(0, barWidth / 2 - Self.leadingFixedWidth - Self.centerClearance)
    }

    var body: some View {
        let noImage = model.currentURL == nil
        HStack(spacing: 4) {
            // 左端: サムネイル一覧・スライドショー ｜ 画像の種類・実際のサイズ
            BarButton(model.showThumbnails ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                      help: "Toggle Thumbnails (H)", disabled: model.files.isEmpty || model.isSlideshowRunning) { model.toggleThumbnails() }
            BarButton(model.isSlideshowRunning ? "pause.rectangle" : "play.rectangle",
                      help: model.isSlideshowRunning ? "Stop Slideshow (Esc)" : "Start Slideshow (Full Screen)",
                      disabled: model.files.count < 2 || (model.isComparing && !model.isSlideshowRunning)) {
                model.toggleSlideshow()
            }

            // 比較表示中は、どの画像の情報かがはっきりしないので出さない
            if let url = model.currentURL, !model.isComparing {
                BarDivider()
                ImageInfoLabel(url: url, modified: model.modificationDates[url])
                    .frame(maxWidth: infoMaxWidth, alignment: .leading)
            }

            Spacer(minLength: 16)

            // 右端: 等倍表示・縮尺率のプルダウン・ズームスライダー（スライドショー中は使えない）
            let zoomDisabled = noImage || model.isSlideshowRunning
            Group {
                ActualSizeButton(model: model, zoom: model.zoom)
                ZoomLevelMenu(model: model, zoom: model.zoom)
                ZoomSlider(model: model, zoom: model.zoom)
            }
            .disabled(zoomDisabled)
            .opacity(zoomDisabled ? 0.35 : 1)

            // 右端: フルスクリーンにする・解除する（画像がなくても、スライドショー中でも使える。
            // スライドショー中に解除すると、Esc と同じくスライドショーも終わる）
            BarDivider()
            BarButton(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                      help: isFullScreen ? "Exit Full Screen (⌃⌘F)" : "Enter Full Screen (⌃⌘F)") {
                model.toggleFullScreen()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { barWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { barWidth = proxy.size.width }
        })
        // 中央: Exif 情報。吹き出しはボタンの上に開く
        // （フルスクリーンでは下部ツールバーごと隠れるので、このボタンも使えない）
        .overlay {
            BarButton("info.circle", help: "Show Exif Information", disabled: noImage || model.isComparing) {
                showExif.toggle()
            }
                .onChange(of: showExif) {
                    onExifShownChange?(showExif)
                    model.exifShownChanged(showExif)   // 開いている間のキー操作を変えるため
                }
                // Esc が押されたら閉じる（キー操作はモデルが受け取って、ここに知らせる）
                .onChange(of: model.exifCloseRequest) { showExif = false }
                // 開いたままツールバーが消えたとき（フルスクリーンの切り替えなど）も、閉じたことを知らせる
                .onDisappear { if showExif { model.exifShownChanged(false) } }
                .popover(isPresented: $showExif, arrowEdge: .top) {
                    if let url = model.currentURL {
                        ExifPanel(url: url)
                    }
                }
        }
        .background(.bar)
        .contentShape(Rectangle())   // バーの上のクリックやダブルクリックが画像に届かないようにする
    }
}

/// 現在の縮尺率を表示し、プルダウンで縮尺率を選べる欄
/// 「実際のサイズ」と「ウィンドウに合わせる」を切り替えるボタン。
/// ウィンドウに合わせた表示のときは「実際のサイズ」のアイコン、それ以外のときは「ウィンドウに合わせる」のアイコンにする
private struct ActualSizeButton: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState

    /// ウィンドウに合わせた表示か（いまの縮尺が、フィットの縮尺と同じ）
    private var isFitted: Bool { abs(zoom.scale - zoom.minScale) < 1e-4 }

    var body: some View {
        // 同じボタンのままアイコンだけ変える（ポインターを乗せたときの表示が途切れないように）
        // 「ウィンドウに合わせる」は、フルスクリーンを解除するボタン（内向きの矢印）と見分けられるように、虫めがねつきのアイコンにする
        BarButton(isFitted ? "1.magnifyingglass" : "arrow.up.left.and.down.right.magnifyingglass",
                  help: isFitted ? "Actual Size (1:1)" : "Fit to Window") {
            model.toggleActualSize()
        }
    }
}

private struct ZoomLevelMenu: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState
    private static let presets = [10, 25, 50, 75, 100, 150, 200, 300, 400]
    /// メニューを置く枠の幅（「888%」とメニューの矢印が収まる幅）
    private static let slotWidth: CGFloat = 48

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
            // 幅は外側の枠（slotWidth）で決めるので、ここでは最小幅を付けない
            Text(verbatim: "\(percent)%")
                .font(.system(size: 12).monospacedDigit())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        // メニューの幅は文字の幅で変わる（数字の幅がそろわないことがあり、100% を超えると桁も増える）。
        // 幅が変わると左の「実際のサイズ」ボタンがずれるので、一番長い「400%」でも収まる幅の枠に入れて、
        // 右寄せで置く（枠の幅は変わらないので、左のボタンは動かない）
        .frame(width: Self.slotWidth, alignment: .trailing)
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
                // 形式の名前（PNG、JPEG など）を短く表示し、Finder と同じ「種類」はツールチップで見せる。
                // 狭くて収まらないときは、この欄だけを末尾から省略する
                Text(verbatim: info.format)
                    .help(info.kind)
                if let size = info.pixelSize {
                    HStack(spacing: 4) {
                        Image(systemName: "photo")
                        Text(verbatim: "\(size.width) × \(size.height)")
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                    .help("Dimensions")
                }
                if let bytes = info.fileSize {
                    HStack(spacing: 4) {
                        Image(systemName: "internaldrive")
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .layoutPriority(1)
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

/// （テストから使えるよう internal にしている）
struct ImageInfo {
    /// 形式の名前（例: PNG、JPEG、HEIC）。下部ツールバーに表示する
    let format: String
    /// Finder の「種類」と同じ表記（例: PNG イメージ）。システムの言語に合わせて表示される。ツールチップに使う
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
            return ImageInfo(format: formatName(of: url), kind: kind,
                             fileSize: fileSize, pixelSize: pixelSize(of: url))
        }.value
    }

    /// 形式の名前。中身から分かればそれを使い（拡張子と中身が違っても正しく出る）、分からなければ拡張子から決める
    static func formatName(of url: URL) -> String {
        var ext = url.pathExtension.lowercased()
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
           let preferred = type.preferredFilenameExtension {
            ext = preferred.lowercased()
        }
        switch ext {
        case "jpg", "jpeg": return "JPEG"
        case "jxl": return "JPEG XL"
        case "jp2", "j2k", "jpf", "jpx": return "JPEG 2000"
        case "tif", "tiff": return "TIFF"
        default: return ext.uppercased()
        }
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
        /// 通知の登録。deinit（メインアクターの外）から外せるよう nonisolated(unsafe) にしている
        nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []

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
            // 通知はメインキュー（queue: .main）で届くので、メインアクターの上で動いていると示してから保存する
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.saveFrame() }
                })
            }
            observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveFrame() }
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

// MARK: - 比較表示

/// サムネイルのチェックボックスで選んだ画像（2〜4 枚）を並べて表示する。
/// どれか 1 枚を拡大・移動すると、ほかの画像も同じように動く
struct CompareView: View {
    @ObservedObject var model: ViewerModel
    @StateObject private var sync = CompareZoomSync()

    var body: some View {
        let urls = model.compareURLs
        VStack(spacing: 12) {
            ForEach(Self.rows(of: urls), id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(row, id: \.self) { url in
                        ComparePane(url: url,
                                    modified: model.modificationDates[url],
                                    rotation: model.rotation(of: url),
                                    // 先頭の画像を、下部ツールバーの縮尺率やキー操作の対象にする
                                    isPrimary: url == urls.first,
                                    sync: sync,
                                    model: model)
                    }
                }
            }
        }
        .padding(12)
        // 並べる画像が変わったら、すべてウィンドウに合わせた表示に戻す（見え方をそろえ直す）
        .onChange(of: urls) { sync.resetAll() }
    }

    /// 並べ方。4 枚のときは 2 × 2、それ以外は横 1 列
    static func rows(of urls: [URL]) -> [[URL]] {
        let columns = urls.count == 4 ? 2 : max(urls.count, 1)
        return stride(from: 0, to: urls.count, by: columns).map {
            Array(urls[$0..<min($0 + columns, urls.count)])
        }
    }
}

/// 比較表示の画像どうしで、拡大率と表示位置をそろえる
@MainActor
final class CompareZoomSync: ObservableObject {
    /// 並べている画像のビュー（閉じたものは自動的に外れる）
    private let views = NSHashTable<CanvasView>.weakObjects()
    /// いまの拡大率と位置（あとから読み込み終えた画像を合わせるのに使う）
    private(set) var state: (zoomFactor: CGFloat, relativeOffset: CGPoint)?

    func register(_ view: CanvasView) {
        views.add(view)
    }

    /// どれか 1 枚の拡大率か位置が変わったら、ほかの画像を同じようにする
    func viewChanged(_ source: CanvasView, zoomFactor: CGFloat, relativeOffset: CGPoint) {
        state = (zoomFactor, relativeOffset)
        for view in views.allObjects where view !== source {
            view.applySyncedView(zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
    }

    /// すべての画像を、ウィンドウに合わせた表示に戻す
    func resetAll() {
        state = nil
        for view in views.allObjects {
            view.resetZoom(animated: false, byUser: false)
        }
    }
}

/// 比較表示の 1 枚分。ふだんの表示と同じ CanvasView を使う（拡大・移動・ダブルクリックなどの操作も同じ）
private struct ComparePane: NSViewRepresentable {
    let url: URL
    let modified: Date?
    let rotation: Int
    let isPrimary: Bool
    let sync: CompareZoomSync
    let model: ViewerModel

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.allowsSwipe = false   // スワイプで前後の画像へは移らない
        view.onViewChange = { [weak sync, weak view] zoomFactor, relativeOffset in
            guard let sync, let view else { return }
            sync.viewChanged(view, zoomFactor: zoomFactor, relativeOffset: relativeOffset)
        }
        view.syncedViewState = { [weak sync] in sync?.state }
        sync.register(view)
        update(view)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        update(view)
    }

    private func update(_ view: CanvasView) {
        view.quarterTurns = rotation
        view.source = .init(url: url, modified: modified)
        if isPrimary {
            // 先頭の画像の縮尺を、下部ツールバーの縮尺率とスライダーに出す。
            // キーやツールバーのズームはこの画像に対して行い、ほかの画像はそれに合わせて動く
            view.onZoomStateChange = { [weak model] scale, minScale, maxScale in
                model?.updateZoomState(scale: scale, minScale: minScale, maxScale: maxScale)
            }
            model.canvas = view
        } else {
            view.onZoomStateChange = nil
        }
        // どの画像でズームしても、フルスクリーンの縮尺率の表示を出す
        view.onUserZoom = { [weak model] in model?.zoom.noteUserZoom() }
    }
}

// MARK: - 名前を付けて保存・画像のサイズ変更・ほかのアプリで開く

/// ツールバーの「…」とメニューバーの「ファイル」に並べる項目
struct ExportMenuItems: View {
    @ObservedObject var model: ViewerModel
    /// メニューバーに出すときは、キーボードショートカットを付ける
    var showsShortcuts = false

    var body: some View {
        let disabled = !model.canExport
        Button("Save As…") { model.saveAs() }
            .keyboardShortcut(showsShortcuts ? KeyboardShortcut("s", modifiers: [.command, .shift]) : nil)
            .disabled(disabled)
        Button("Resize Image…") { model.showResize = true }
            .disabled(disabled)
        Divider()
        // ⌘C はキー操作の側で受ける（メニューの「コピー」は、文字を入力する欄でも使うため）
        Button("Copy Image (⌘C)") { model.copyCurrentImage() }
            .disabled(disabled)
        Button("Recognize Text…") { model.recognizeTextInCurrentImage() }
            .keyboardShortcut(showsShortcuts ? KeyboardShortcut("t", modifiers: [.command, .shift]) : nil)
            .disabled(disabled)
        Button("Set as Desktop Picture") { model.setCurrentImageAsDesktopPicture() }
            .disabled(disabled)
        Divider()
        OpenWithMenu(model: model)
            .disabled(disabled)
    }
}

/// 「プログラムから開く」: 表示中の画像を開けるアプリの一覧（いつも使うアプリが先頭）
struct OpenWithMenu: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Menu("Open With") {
            ForEach(model.applicationsForCurrentImage(), id: \.self) { app in
                Button {
                    model.openCurrentImage(withApplication: app)
                } label: {
                    Label {
                        Text(ViewerModel.applicationName(app))
                    } icon: {
                        Image(nsImage: ViewerModel.applicationIcon(app))
                    }
                }
            }
            Divider()
            Button("Other…") { model.openCurrentImageWithOtherApplication() }
        }
    }
}

/// 「画像のサイズ変更」のパネル。幅か高さを決めると、縦横の比を保ってもう一方も決まる。
/// 縮小したコピーを保存し、元のファイルは変えない（元より大きくはできない）
struct ResizeView: View {
    @ObservedObject var model: ViewerModel
    @Environment(\.dismiss) private var dismiss

    /// 元の大きさ（EXIF の向きと、表示上の回転を反映したピクセル数）
    @State private var original: (width: Int, height: Int) = (0, 0)
    @State private var width = 0
    @State private var height = 0

    private var widthBinding: Binding<Int> {
        Binding(get: { width }, set: { newValue in
            width = min(max(newValue, 1), max(original.width, 1))
            height = ViewerModel.resizedHeight(forWidth: width, original: original)
        })
    }

    private var heightBinding: Binding<Int> {
        Binding(get: { height }, set: { newValue in
            height = min(max(newValue, 1), max(original.height, 1))
            width = ViewerModel.resizedWidth(forHeight: height, original: original)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Resize Image").font(.title2.bold())

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Original Size")
                    Text(verbatim: "\(original.width) × \(original.height) px")
                        .foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Width")
                    HStack(spacing: 6) {
                        TextField("Width", value: widthBinding, format: .number)
                            .labelsHidden()
                            .frame(width: 90)
                        Text(verbatim: "px").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Height")
                    HStack(spacing: 6) {
                        TextField("Height", value: heightBinding, format: .number)
                            .labelsHidden()
                            .frame(width: 90)
                        Text(verbatim: "px").foregroundStyle(.secondary)
                    }
                }
            }

            // よく使う大きさ（元の大きさに対する割合）
            HStack(spacing: 8) {
                ForEach([0.25, 0.5, 0.75], id: \.self) { ratio in
                    Button {
                        widthBinding.wrappedValue = max(1, Int((Double(original.width) * ratio).rounded()))
                    } label: {
                        Text(ratio, format: .percent)
                    }
                }
            }

            Text("A resized copy is saved. The original file is not changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save…") {
                    let size = (width, height)
                    dismiss()
                    // パネルを閉じてから、保存の画面を出す
                    DispatchQueue.main.async { model.saveResized(width: size.0, height: size.1) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(width < 1 || height < 1)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            guard let size = model.currentExportSize else { return }
            original = size
            width = size.width
            height = size.height
        }
    }
}

// MARK: - テキストの読み取り

/// 画像の中の文字を読み取って表示するパネル。文字は選んでコピーしたり、直したりできる
struct TextRecognitionView: View {
    let target: TextRecognitionTarget
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recognized Text").font(.title2.bold())

            Group {
                if !finished {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Recognizing Text…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if text.isEmpty {
                    Text("No text was found in this image.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                }
            }
            .frame(height: 300)

            HStack {
                Spacer()
                Button("Copy All") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                }
                .disabled(text.isEmpty)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            let url = target.url
            let quarterTurns = target.quarterTurns
            let lines = await Task.detached(priority: .userInitiated) {
                ViewerModel.recognizeText(in: url, quarterTurns: quarterTurns)
            }.value
            text = lines.joined(separator: "\n")
            finished = true
        }
    }
}
