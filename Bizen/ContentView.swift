import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: ViewerModel

    // 画像の上に浮かぶボタンバーの表示状態（マウスを動かすと現れ、しばらく動かさないと消える）
    @State private var barVisible = true
    @State private var barHovering = false
    @State private var hideWork: DispatchWorkItem?

    /// 画像がないときとグリッド表示中は、常に表示する
    private var isBarShown: Bool { barVisible || model.files.isEmpty || model.showGrid }

    var body: some View {
        ZStack {
            if model.files.isEmpty {
                placeholder
            } else if model.showGrid {
                GridView(model: model)
            } else {
                ImageCanvas(url: model.currentURL, rotation: model.currentRotation, model: model)
            }
        }
        .overlay(alignment: .bottom) {
            Group {
                if !model.showGrid, let percent = model.scalePopup {
                    Text("\(percent)%")
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.horizontal, 16)
                        .padding(.bottom, isBarShown ? 72 : 16)   // バーが下にあるときは、その上に表示
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: model.scalePopup)
        }
        .overlay(alignment: .bottom) {
            FloatingBar(model: model)
                .padding(.bottom, 12)
                .opacity(isBarShown ? 1 : 0)
                .allowsHitTesting(isBarShown)
                .animation(.easeInOut(duration: 0.25), value: isBarShown)
                .onHover { hovering in
                    barHovering = hovering
                    if hovering { revealBar() }
                }
        }
        .onContinuousHover { phase in
            if case .active = phase { revealBar() }
        }
        .frame(minWidth: 960, minHeight: 640)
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

    /// バーを表示し、マウスが動かなくなって一定時間たったら隠す
    private func revealBar() {
        barVisible = true
        hideWork?.cancel()
        guard !barHovering else { return }
        let work = DispatchWorkItem { if !barHovering { barVisible = false } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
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

/// 画像の上に浮かべるボタンバー（ツールバーの代わり）
private struct FloatingBar: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        let noImage = model.currentURL == nil
        HStack(spacing: 4) {
            BarButton("folder", help: "Open File (⌘O)") { model.openPanel() }
            BarButton("chevron.left", help: "Previous Image (K)", disabled: model.files.count < 2) { model.previous() }
            BarButton("chevron.right", help: "Next Image (J)", disabled: model.files.count < 2) { model.next() }
            BarButton(model.showGrid ? "square.grid.2x2.fill" : "square.grid.2x2",
                      help: "Toggle Grid View (H)", disabled: model.files.isEmpty) { model.toggleGrid() }

            BarDivider()

            BarButton("minus.magnifyingglass", help: "Zoom Out (- / O)", disabled: noImage || model.showGrid) { model.zoomOut() }
            BarButton("1.magnifyingglass", help: "Actual Size (1:1)", disabled: noImage || model.showGrid) { model.actualSize() }
            BarButton("plus.magnifyingglass", help: "Zoom In (+ / I)", disabled: noImage || model.showGrid) { model.zoomIn() }

            BarDivider()

            // 回転は表示のみ。ファイルは変更しない
            BarButton("rotate.left", help: "Rotate Left 90° (view only)", disabled: noImage || model.showGrid) { model.rotateLeft() }
            BarButton("rotate.right", help: "Rotate Right 90° (view only)", disabled: noImage || model.showGrid) { model.rotateRight() }

            BarDivider()

            BarButton("trash", help: "Move the Current File to the Trash", disabled: noImage) { model.moveToTrash() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        .contentShape(Capsule())   // バーの上のクリックやダブルクリックが画像に届かないようにする
    }
}

private struct BarButton: View {
    let systemImage: String
    let help: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, help: String, disabled: Bool = false, action: @escaping () -> Void) {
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

private struct BarDivider: View {
    var body: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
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
