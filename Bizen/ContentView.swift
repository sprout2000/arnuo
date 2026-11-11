import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: ViewerModel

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
                        .padding(16)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: model.scalePopup)
        }
        .frame(minWidth: 960, minHeight: 640)
        .navigationTitle(model.currentURL?.lastPathComponent ?? "Bizen")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.openPanel() } label: {
                    Label("Open", systemImage: "folder")
                }
                .help("Open File (⌘O)")

                Button { model.previous() } label: {
                    Label("Previous Image", systemImage: "chevron.left")
                }
                .help("Previous Image (K)")
                .disabled(model.files.count < 2)

                Button { model.next() } label: {
                    Label("Next Image", systemImage: "chevron.right")
                }
                .help("Next Image (J)")
                .disabled(model.files.count < 2)

                Button { model.toggleGrid() } label: {
                    Label("Grid View",
                          systemImage: model.showGrid ? "square.grid.2x2.fill" : "square.grid.2x2")
                }
                .help("Toggle Grid View (H)")
                .disabled(model.files.isEmpty)
            }
            // 前のグループとの区切り
            ToolbarItem(placement: .navigation) {
                Divider().frame(height: 16).padding(.horizontal, 6)
            }
            // ズーム操作（ファイル名の左側、前のグループとは別）
            ToolbarItemGroup(placement: .navigation) {
                Button { model.zoomOut() } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .help("Zoom Out (- / O)")
                .disabled(model.currentURL == nil || model.showGrid)

                Button { model.actualSize() } label: {
                    Label("Actual Size", systemImage: "1.magnifyingglass")
                }
                .help("Actual Size (1:1)")
                .disabled(model.currentURL == nil || model.showGrid)

                Button { model.zoomIn() } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .help("Zoom In (+ / I)")
                .disabled(model.currentURL == nil || model.showGrid)
            }
            // ズームとの区切り
            ToolbarItem(placement: .navigation) {
                Divider().frame(height: 16).padding(.horizontal, 6)
            }
            // 回転（表示のみ・ファイルは変更しない）
            ToolbarItemGroup(placement: .navigation) {
                Button { model.rotateLeft() } label: {
                    Label("Rotate Left", systemImage: "rotate.left")
                }
                .help("Rotate Left 90° (view only)")
                .disabled(model.currentURL == nil || model.showGrid)

                Button { model.rotateRight() } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                }
                .help("Rotate Right 90° (view only)")
                .disabled(model.currentURL == nil || model.showGrid)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.moveToTrash() } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .help("Move the Current File to the Trash")
                .disabled(model.currentURL == nil || model.showGrid)
            }
        }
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
