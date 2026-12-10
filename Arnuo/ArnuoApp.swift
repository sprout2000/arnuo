import SwiftUI

@main
struct ArnuoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = ViewerModel.shared

    var body: some Scene {
        // 単一ウィンドウ。Finder から開いても新しいウィンドウは増えない
        Window("Arnuo", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(ContentView.minimumWindowSize)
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
            // 名前を付けて保存（⇧⌘S）・画像のサイズ変更・プログラムから開く
            CommandGroup(replacing: .saveItem) {
                ExportMenuItems(model: model, showsShortcuts: true)
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") { model.printCurrent() }
                    .keyboardShortcut("p", modifiers: .command)
            }
            // 表示メニュー: ダークモード・ライトモードの切り替え
            CommandGroup(after: .toolbar) {
                AppearanceMenu()
            }
            CommandMenu("Image") {
                EditMenuItem(model: model)
                Divider()
                Button("Next Image") { model.next() }
                    .keyboardShortcut("n", modifiers: .control)
                Button("Previous Image") { model.previous() }
                    .keyboardShortcut("p", modifiers: .control)
                Divider()
                Button("Toggle Thumbnails") { model.toggleThumbnails() }
                    .keyboardShortcut("g", modifiers: .control)
            }
        }
    }
}

/// アプリの見た目（ダークモード・ライトモード）。「自動」ならシステムの設定に従い、それ以外は選んだほうで表示する
enum AppearanceMode: String, CaseIterable, Identifiable {
    /// システムの設定（「システム設定」→「外観」）に従う
    case system
    case dark
    case light

    static let key = "ArnuoAppearance"
    /// 初めて起動したとき（まだ選んでいないとき）は、システムの設定に従う
    static let defaultMode: AppearanceMode = .system

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "Auto"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    static var current: AppearanceMode { resolve(in: .standard) }

    /// 保存してある見た目。まだ選んでいないときや、知らない値のときは既定（自動）
    static func resolve(in defaults: UserDefaults) -> AppearanceMode {
        defaults.string(forKey: key).flatMap(AppearanceMode.init(rawValue:)) ?? defaultMode
    }

    /// アプリで使う見た目。nil はシステムの設定に従う
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .dark: .darkAqua
        case .light: .aqua
        }
    }

    /// アプリ全体（ウィンドウ・メニュー・ダイアログ）の見た目を切り替える
    @MainActor
    func apply() {
        NSApp.appearance = appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

/// 表示メニューの「Appearance」。選んでいるほうにチェックが付く
private struct AppearanceMenu: View {
    @AppStorage(AppearanceMode.key) private var mode: AppearanceMode = AppearanceMode.defaultMode

    var body: some View {
        Picker("Appearance", selection: $mode) {
            ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: mode) { mode.apply() }
    }
}

/// 前後の画像へ移るときのアニメーション（設定で選ぶ）
enum TransitionStyle: String, CaseIterable, Identifiable {
    /// アニメーションしない
    case none
    /// 横にスライドする（2本指スワイプも使える）
    case slide
    /// 前の画像が薄れながら、次の画像が浮かんでくる（最初の状態）
    case crossfade

    static let key = "ArnuoTransitionStyle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .none: "None"
        case .slide: "Slide"
        case .crossfade: "Crossfade"
        }
    }

    /// まだ選んでいないときのアニメーション
    static let defaultStyle: TransitionStyle = .crossfade

    /// いまの設定（ふだんの設定から読む）
    static var current: TransitionStyle {
        resolve(in: .standard)
    }

    /// 保存場所 defaults から、アニメーションの設定を読む。まだ選んでいなければクロスフェード。
    /// 前の版の「画像を切り替えるときにスライドする」がオンなら、スライドとして引き継ぐ。
    /// （テストでは、使い捨ての保存場所を渡して、ふだんの設定を書き換えずに確かめる）
    static func resolve(in defaults: UserDefaults) -> TransitionStyle {
        if let style = defaults.string(forKey: key).flatMap(TransitionStyle.init(rawValue:)) {
            return style
        }
        return defaults.bool(forKey: ViewerModel.slideTransitionKey) ? .slide : defaultStyle
    }
}

/// メニューの「Move to Trash」（⌘Delete）。
/// 画像がないときとスライドショー中はグレーにするため、モデルの変化を見張るビューにしている
private struct TrashMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Move to Trash") { model.moveToTrash() }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.currentURL == nil || model.isSlideshowRunning || model.isComparing || model.isEditing)
    }
}

/// メニューの「Edit Image」（⌘E）。画像がないときや比較表示中などはグレーにする
private struct EditMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Edit Image") { model.startEditing() }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!model.canExport)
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
    @AppStorage(AppearanceMode.key)
    private var appearance: AppearanceMode = AppearanceMode.defaultMode
    @AppStorage(TransitionStyle.key)
    private var transition: TransitionStyle = TransitionStyle.current

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.title2.weight(.semibold))

            GroupBox {
                HStack(spacing: 10) {
                    Text("Mode")
                    Spacer(minLength: 12)
                    Picker("Mode", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(6)
            } label: {
                Text("Appearance").font(.headline)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    // 見出しは切り替えボタンの上に置き、長い言語でも折り返さないようにする
                    Text("When switching images")
                    Picker("When switching images", selection: $transition) {
                        ForEach(TransitionStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    // 2本指スワイプは、スライドを選んだときだけ使えることを添える
                    Text("With Slide, you can also swipe left or right with two fingers on a trackpad to move between images.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            } label: {
                Text("Animation").font(.headline)
            }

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
        .onChange(of: appearance) { appearance.apply() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Finder（ファイル関連付け）や Dock へのドロップで開かれたとき
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        ViewerModel.shared.open(url: url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 選んでいるモードで起動する（初めては、システムの設定に従う）
        AppearanceMode.current.apply()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // ⌘Q などで終了するとき。編集中で変更があれば、破棄してよいかを尋ねる
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ViewerModel.shared.replyToTermination()
    }
}
