import AppKit
import ImageIO
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: ViewerModel

    // 左右の「前へ」「次へ」ボタンの表示状態（マウスを動かすと現れ、しばらく動かさないとフェードアウトする）
    @State private var navVisible = true
    @State private var navHovering = false
    @State private var navHideWork: DispatchWorkItem?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if model.files.isEmpty {
                    placeholder
                } else {
                    ImageCanvas(url: model.currentURL, rotation: model.currentRotation, model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .overlay(alignment: .top) {
                Group {
                    if let percent = model.scalePopup {
                        Text("\(percent)%")
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.horizontal, 16)
                            .padding(.top, 16)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.2), value: model.scalePopup)
            }
            // 前後の画像へ移動するボタンは、画像の左右にフローティング表示する
            .overlay {
                if model.files.count > 1 {
                    HStack {
                        SideNavButton("chevron.left", help: "Previous Image (K)", onHoverChange: navHover) { model.previous() }
                        Spacer(minLength: 0)
                        SideNavButton("chevron.right", help: "Next Image (J)", onHoverChange: navHover) { model.next() }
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

            // サムネイル一覧（グリッドボタン／H キーで表示・非表示）
            if model.showThumbnails, !model.files.isEmpty {
                Divider()
                ThumbnailStrip(model: model)
                    .background(.bar)
            }

            // ウィンドウ下端に固定したツールバー（常に表示）
            Divider()
            BottomToolbar(model: model)
        }
        .frame(minWidth: 960, minHeight: 640)
        // ウィンドウ上部（タイトルバー）のツールバー
        .toolbar {
            // 左寄せ: 開く・右に回転・印刷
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
                .disabled(model.currentURL == nil)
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

/// ウィンドウ下端に固定するツールバー
private struct BottomToolbar: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        let noImage = model.currentURL == nil
        ZStack {
            // 左端: サムネイル一覧・スライドショー ｜ 画像の種類・実際のサイズ
            HStack(spacing: 4) {
                BarButton(model.showThumbnails ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                          help: "Toggle Thumbnails (H)", disabled: model.files.isEmpty) { model.toggleThumbnails() }
                BarButton(model.isSlideshowRunning ? "pause.rectangle" : "play.rectangle",
                          help: model.isSlideshowRunning ? "Stop Slideshow (Esc)" : "Start Slideshow",
                          disabled: model.files.count < 2) { model.toggleSlideshow() }

                if let url = model.currentURL {
                    BarDivider()
                    ImageInfoLabel(url: url)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)

            centerButtons(noImage: noImage)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .contentShape(Rectangle())   // バーの上のクリックやダブルクリックが画像に届かないようにする
    }

    /// 中央に並べるボタン（ズーム）
    private func centerButtons(noImage: Bool) -> some View {
        HStack(spacing: 4) {
            BarButton("minus.magnifyingglass", help: "Zoom Out (- / O)", disabled: noImage) { model.zoomOut() }
            BarButton("1.magnifyingglass", help: "Actual Size (1:1)", disabled: noImage) { model.actualSize() }
            BarButton("plus.magnifyingglass", help: "Zoom In (+ / I)", disabled: noImage) { model.zoomIn() }
        }
    }
}

/// 表示中の画像の種類と実際のサイズ（ピクセル数）
private struct ImageInfoLabel: View {
    let url: URL
    @State private var info: ImageInfo?

    var body: some View {
        HStack(spacing: 12) {
            if let info {
                Text(info.kind)
                    .help(info.kind)
                if let size = info.pixelSize {
                    Text(verbatim: "\(size.width) × \(size.height)")
                        .monospacedDigit()
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .task(id: url) { info = await ImageInfo.load(url) }
    }
}

private struct ImageInfo {
    /// Finder の「種類」と同じ表記（例: PNG イメージ）。システムの言語に合わせて表示される
    let kind: String
    let pixelSize: (width: Int, height: Int)?

    static func load(_ url: URL) async -> ImageInfo {
        await Task.detached(priority: .utility) {
            let kind = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
                ?? url.pathExtension.uppercased()
            return ImageInfo(kind: kind, pixelSize: pixelSize(of: url))
        }.value
    }

    private static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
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
    let onHoverChange: (Bool) -> Void
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, help: LocalizedStringKey,
         onHoverChange: @escaping (Bool) -> Void = { _ in }, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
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
        .opacity(hovering ? 1 : 0.6)
        .scaleEffect(hovering ? 1.06 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0; onHoverChange($0) }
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
            window.contentMinSize = NSSize(width: 960, height: 640)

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
