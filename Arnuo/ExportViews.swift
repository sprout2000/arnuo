import AppKit
import SwiftUI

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
                        // アプリのアイコンを、色を付けたまま表示する（メニューでは、何もしないと単色にされたり、出なかったりする）
                        Image(nsImage: ViewerModel.applicationIcon(app))
                            .renderingMode(.original)
                    }
                }
                // メニューの項目に、名前とアイコンの両方を出す
                .labelStyle(.titleAndIcon)
            }
            Divider()
            // Finder: 画像のファイルを選んだ状態で、そのフォルダを Finder で開く
            if let finder = ViewerModel.finderURL {
                Button {
                    model.revealCurrentImageInFinder()
                } label: {
                    Label {
                        Text(ViewerModel.applicationName(finder))
                    } icon: {
                        Image(nsImage: ViewerModel.applicationIcon(finder))
                            .renderingMode(.original)
                    }
                }
                .labelStyle(.titleAndIcon)
            }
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
