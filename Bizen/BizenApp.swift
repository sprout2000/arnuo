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
        .windowResizability(.contentMinSize)
        .commands {
            // アプリケーションメニューの「設定…」（⌘,）。別ウィンドウではなく、シートで表示する
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open…") { model.openPanel() }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                TrashMenuItem(model: model)
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") { model.printCurrent() }
                    .keyboardShortcut("p", modifiers: .command)
            }
            CommandMenu("Image") {
                Button("Next Image") { model.next() }
                    .keyboardShortcut("n", modifiers: .control)
                Button("Previous Image") { model.previous() }
                    .keyboardShortcut("p", modifiers: .control)
                Divider()
                Button("Toggle Thumbnails") { model.toggleThumbnails() }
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

/// メニューの「Move to Trash」（⌘Delete）。
/// 画像がないときとスライドショー中はグレーにするため、モデルの変化を見張るビューにしている
private struct TrashMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Move to Trash") { model.moveToTrash() }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.currentURL == nil || model.isSlideshowRunning)
    }
}

/// 「設定」パネル。画像のウィンドウにシートとして表示する（閉じるまでウィンドウを操作できないモーダル）
///
/// スクロールが出ないよう Form は使わず、中身の大きさに合わせて縦に並べる
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ViewerModel.slideshowIntervalKey)
    private var interval: Double = ViewerModel.defaultSlideshowInterval
    @AppStorage(ViewerModel.skipTrashConfirmationKey)
    private var skipTrashConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.title2.weight(.semibold))

            GroupBox {
                HStack(spacing: 10) {
                    Text("Interval")
                    Spacer(minLength: 12)
                    Slider(value: $interval, in: ViewerModel.slideshowIntervalRange, step: 1)
                        .frame(width: 180)
                    // 秒数はシステムの言語に合わせた単位で表示する（例: 3 秒）
                    Text(verbatim: Duration.seconds(Int(interval))
                        .formatted(.units(allowed: [.seconds], width: .abbreviated)))
                        .monospacedDigit()
                        .frame(minWidth: 48, alignment: .trailing)
                }
                .padding(6)
            } label: {
                Text("Slideshow").font(.headline)
            }

            GroupBox {
                // 保存している値は「確認しない」なので、反転して表示する
                Toggle("Ask before moving files to the Trash", isOn: Binding(
                    get: { !skipTrashConfirmation },
                    set: { skipTrashConfirmation = !$0 }
                ))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Trash").font(.headline)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)   // Return でも閉じる
            }
        }
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { dismiss() }   // Esc でも閉じる
        .onChange(of: interval) { ViewerModel.shared.slideshowIntervalDidChange() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Finder（ファイル関連付け）や Dock へのドロップで開かれたとき
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        ViewerModel.shared.open(url: url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // システムの設定にかかわらず、常にダークモードで起動する
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
