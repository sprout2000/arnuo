import SwiftUI

@main
struct BizenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = ViewerModel.shared

    var body: some Scene {
        // 単一ウィンドウ。Finder から開いても新しいウィンドウは増えない
        Window("Bizen", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openPanel() }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Move to Trash") { model.moveToTrash() }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Menu("Appearance") {
                    Button("Light") { model.setAppearance(.light) }
                    Button("Dark") { model.setAppearance(.dark) }
                    Button("Match System") { model.setAppearance(nil) }
                    Divider()
                    Button("Toggle Light/Dark") { model.toggleAppearance() }
                        .keyboardShortcut("d", modifiers: .control)
                }
            }
            CommandMenu("Image") {
                Button("Next Image") { model.next() }
                    .keyboardShortcut("n", modifiers: .control)
                Button("Previous Image") { model.previous() }
                    .keyboardShortcut("p", modifiers: .control)
                Divider()
                Button("Toggle Grid View") { model.toggleGrid() }
                    .keyboardShortcut("g", modifiers: .control)
            }
            // Help メニューの "Bizen Help" でブラウザを開く
            CommandGroup(replacing: .help) {
                Button("Bizen Help") {
                    if let url = URL(string: "https://github.com/sprout2000/Bizen#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Finder（ファイル関連付け）や Dock へのドロップで開かれたとき
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        ViewerModel.shared.open(url: url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ViewerModel.shared.applyStoredAppearance()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
