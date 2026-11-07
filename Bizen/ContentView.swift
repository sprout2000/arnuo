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
                ImageCanvas(url: model.currentURL, model: model)
            }
        }
        .frame(minWidth: 480, minHeight: 320)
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
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.moveToTrash() } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .help("Move the Current File to the Trash")
                .disabled(model.currentURL == nil)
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
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObserverView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowObserverView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let name = "BizenMainWindow"
            window.setFrameUsingName(name)
            window.setFrameAutosaveName(name)
        }
    }
}
