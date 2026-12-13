import AppKit
import SwiftUI

// MARK: - Save As, Resize Image and Open With

/// The items in the … button of the toolbar and in the File menu
struct ExportMenuItems: View {
    @ObservedObject var model: ViewerModel
    /// Adds keyboard shortcuts when shown in the menu bar
    var showsShortcuts = false

    var body: some View {
        // In the menu bar, also disabled while a sheet is shown (the toolbar is behind the sheet then)
        let disabled = !model.canExport || (showsShortcuts && model.isSheetShown)
        Button("Save As…") { model.saveAs() }
            .keyboardShortcut(showsShortcuts ? KeyboardShortcut("s", modifiers: [.command, .shift]) : nil)
            .disabled(disabled)
        Button("Resize Image…") { model.showResize = true }
            .disabled(disabled)
        Divider()
        // ⌘C is handled by the key handling (the Copy menu item is also used in text fields)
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

/// Open With: the apps that can open the current image (the default app first)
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
                        // Show app icons in color (menus otherwise make them monochrome or hide them)
                        Image(nsImage: ViewerModel.applicationIcon(app))
                            .renderingMode(.original)
                    }
                }
                // Show both the name and the icon in the menu item
                .labelStyle(.titleAndIcon)
            }
            Divider()
            // Finder: open the folder in Finder with the image file selected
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

/// The Resize Image panel. Setting the width or height sets the other, keeping the aspect ratio.
/// Saves a smaller copy and leaves the original unchanged (it can't be made larger than the original)
struct ResizeView: View {
    @ObservedObject var model: ViewerModel
    @Environment(\.dismiss) private var dismiss

    /// The image to resize (the image shown when the panel opened)
    @State private var url: URL?
    /// Its file identifier (to find it if it's renamed while the panel is open)
    @State private var identifier: UInt64?
    /// The identifiers of all the images listed when the panel was opened (to tell a rename from a file saved anew)
    @State private var listedIdentifiers: Set<UInt64> = []
    /// The original size (pixels, with the EXIF orientation and the on-screen rotation applied)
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

            // Common sizes (relative to the original size)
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
                    // Finish editing a number that was typed but not yet confirmed with Return (so it's used)
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    guard let url else { return }
                    let size = (width, height)
                    dismiss()
                    // Close the panel before showing the save dialog
                    let identifier = identifier, listedIdentifiers = listedIdentifiers
                    DispatchQueue.main.async {
                        model.saveResized(url, identifier: identifier, listedIdentifiers: listedIdentifiers,
                                          width: size.0, height: size.1)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(width < 1 || height < 1)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            url = model.currentURL
            identifier = model.currentURL.flatMap { model.fileIdentifiers[$0] }
            listedIdentifiers = Set(model.fileIdentifiers.values)
            guard let size = model.currentExportSize else { return }
            original = size
            width = size.width
            height = size.height
        }
    }
}
