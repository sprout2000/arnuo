import SwiftUI

@main
struct ArnuoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let model = ViewerModel.shared

    var body: some Scene {
        // A single window. Opening files from Finder doesn't add more windows
        Window("Arnuo", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(ContentView.defaultWindowSize)
        .windowResizability(.contentMinSize)
        .commands {
            // Settings… (⌘,) in the application menu, shown as a sheet rather than a separate window
            CommandGroup(replacing: .appSettings) {
                SettingsMenuItem(model: model)
            }
            CommandGroup(replacing: .newItem) {
                OpenMenuItem(model: model)
            }
            CommandGroup(after: .newItem) {
                TrashMenuItem(model: model)
            }
            // Close (⌘W), Save As (⇧⌘S), Resize Image and Open With
            CommandGroup(replacing: .saveItem) {
                // Close asks first while editing (the window's close button does the same)
                Button("Close") { model.closeWindow(NSApp.keyWindow) }
                    .keyboardShortcut("w", modifiers: .command)
                Divider()
                ExportMenuItems(model: model, showsShortcuts: true)
            }
            CommandGroup(replacing: .printItem) {
                PrintMenuItem(model: model)
            }
            // View menu: switch between dark and light mode
            CommandGroup(after: .toolbar) {
                AppearanceMenu()
            }
            CommandMenu("Image") {
                EditMenuItem(model: model)
                Divider()
                NavigationMenuItems(model: model)
            }
        }
    }
}

/// The app's appearance (dark or light). Auto follows the system setting; otherwise the chosen one is used
enum AppearanceMode: String, CaseIterable, Identifiable {
    /// Follows the system setting (System Settings > Appearance)
    case system
    case dark
    case light

    static let key = "ArnuoAppearance"
    /// On first launch (nothing chosen yet), follow the system setting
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

    /// The saved appearance. The default (Auto) if nothing was chosen yet or the value is unknown
    static func resolve(in defaults: UserDefaults) -> AppearanceMode {
        defaults.string(forKey: key).flatMap(AppearanceMode.init(rawValue:)) ?? defaultMode
    }

    /// The appearance to use in the app. nil follows the system setting
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: nil
        case .dark: .darkAqua
        case .light: .aqua
        }
    }

    /// Switches the appearance of the whole app (windows, menus and dialogs)
    @MainActor
    func apply() {
        NSApp.appearance = appearanceName.flatMap { NSAppearance(named: $0) }
    }
}

/// Appearance in the View menu. The chosen one is checked
private struct AppearanceMenu: View {
    @AppStorage(AppearanceMode.key) private var mode: AppearanceMode = AppearanceMode.defaultMode

    var body: some View {
        Picker("Appearance", selection: $mode) {
            ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: mode) { mode.apply() }
    }
}

/// The animation when moving to the previous or next image (chosen in Settings)
enum TransitionStyle: String, CaseIterable, Identifiable {
    /// No animation
    case none
    /// Slides sideways (a two-finger swipe also works)
    case slide
    /// The previous image fades out while the next one fades in (the default)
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

    /// The animation when nothing has been chosen yet
    static let defaultStyle: TransitionStyle = .crossfade

    /// The current setting (read from the standard defaults)
    static var current: TransitionStyle {
        resolve(in: .standard)
    }

    /// Reads the animation setting from defaults. Crossfade if nothing has been chosen yet.
    /// If the older "Slide when switching images" setting is on, it carries over as Slide.
    /// (Tests pass throwaway defaults so they don't change the real settings)
    static func resolve(in defaults: UserDefaults) -> TransitionStyle {
        if let style = defaults.string(forKey: key).flatMap(TransitionStyle.init(rawValue:)) {
            return style
        }
        return defaults.bool(forKey: ViewerModel.slideTransitionKey) ? .slide : defaultStyle
    }
}

/// Open… (⌘O). Disabled while a panel or sheet is open (e.g. Settings or Resize Image), as the other image commands are,
/// so the image behind it isn't replaced while it's up
private struct OpenMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Open…") {
            guard !model.isSheetShown else { return }
            model.openPanel()
        }
        .keyboardShortcut("o", modifiers: .command)
        .disabled(model.isSheetShown)
    }
}

/// Settings… (⌘,) in the application menu. Disabled while another sheet is shown
/// (Settings is a sheet too, and a window can show only one sheet)
private struct SettingsMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Settings…") {
            guard !model.isSheetShown else { return }
            model.showSettings = true
        }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(model.isSheetShown)
    }
}

/// Move to Trash (⌘Delete) in the menu.
/// A view that observes the model, so the item is disabled when there's no image and during a slideshow
private struct TrashMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Move to Trash") { model.moveToTrash() }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(!model.canExport || model.isSheetShown)
    }
}

/// Print (⌘P) in the menu. Disabled when there's no image, during a slideshow, while comparing or editing, and while
/// a sheet is shown
private struct PrintMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Print…") { model.printCurrent() }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(!model.canExport || model.isSheetShown)
    }
}

/// Next Image (⌃N), Previous Image (⌃P), First and Last Image (Home, End) and Toggle Thumbnails (⌃G) in the Image menu.
/// Disabled when they can't be used, and while a sheet is shown (so ⌃N / ⌃P move between lines in a sheet's text,
/// rather than switching the image behind it)
private struct NavigationMenuItems: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Next Image") { model.next() }
            .keyboardShortcut("n", modifiers: .control)
            .disabled(!model.canGoNext || model.isSlideshowRunning || model.isSheetShown)
        Button("Previous Image") { model.previous() }
            .keyboardShortcut("p", modifiers: .control)
            .disabled(!model.canGoPrevious || model.isSlideshowRunning || model.isSheetShown)
        // Home and End are handled by the key handling, not given to these items: a menu shortcut without a
        // modifier would also take Home and End from text fields
        Button("First Image (↖)") { model.first() }
            .disabled(!model.canGoPrevious || model.isSlideshowRunning || model.isSheetShown)
        Button("Last Image (↘)") { model.last() }
            .disabled(!model.canGoNext || model.isSlideshowRunning || model.isSheetShown)
        Divider()
        Button("Toggle Thumbnails") { model.toggleThumbnails() }
            .keyboardShortcut("g", modifiers: .control)
            .disabled(model.files.isEmpty || model.isSlideshowRunning || model.isSheetShown || model.isEditing)
    }
}

/// Edit Image (⌘E) in the menu. Disabled when there's no image, while comparing, and so on
private struct EditMenuItem: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        Button("Edit Image") { model.startEditing() }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!model.canExport || model.isSheetShown)
    }
}

/// The Settings panel, shown as a sheet on the image window (modal: the window can't be used until it's closed)
///
/// Laid out vertically to fit its content, without a Form, so no scroll bar appears
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ViewerModel.slideshowIntervalKey)
    private var interval: Double = ViewerModel.defaultSlideshowInterval
    /// The interval in the unit of the system language (e.g. 3 sec)
    private var intervalText: String {
        Duration.seconds(Int(clampedInterval)).formatted(.units(allowed: [.seconds], width: .abbreviated))
    }
    /// The stored interval within the slider's range (a value written outside the app may be huge or NaN,
    /// which would trap when converted to Int)
    private var clampedInterval: Double { ViewerModel.clampedSlideshowInterval(interval) }
    /// The slider's binding: reads the clamped value, writes the chosen one
    private var intervalBinding: Binding<Double> {
        Binding(get: { clampedInterval }, set: { interval = $0 })
    }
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
                    // Put the heading above the picker so long languages don't wrap
                    Text("When switching images")
                    Picker("When switching images", selection: $transition) {
                        ForEach(TransitionStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    // Note that the two-finger swipe works only when Slide is chosen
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
                    Slider(value: intervalBinding, in: ViewerModel.slideshowIntervalRange, step: 1)
                        .frame(width: 180)
                        // Name it after the text beside it, and read the seconds as shown (by default it's read as
                        // a percentage of the range)
                        .accessibilityLabel("Interval")
                        .accessibilityValue(Text(verbatim: intervalText))
                    // Show the seconds in the unit of the system language (e.g. 3 sec)
                    Text(verbatim: intervalText)
                        .monospacedDigit()
                        .frame(minWidth: 48, alignment: .trailing)
                }
                .padding(6)
            } label: {
                Text("Slideshow").font(.headline)
            }

            GroupBox {
                // The saved value is "don't ask", so show it inverted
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
                    .keyboardShortcut(.defaultAction)   // Return also closes it
            }
        }
        .padding(20)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand { dismiss() }   // Esc also closes it
        .onChange(of: interval) { ViewerModel.shared.slideshowIntervalDidChange() }
        .onChange(of: appearance) { appearance.apply() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // When opened from Finder (file association) or by dropping on the Dock icon
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        ViewerModel.shared.open(url: url)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launch with the chosen mode (the first time, follow the system setting)
        AppearanceMode.current.apply()
        // Rotated copies made for sharing aren't needed after quitting; remove those left by Arnuo processes no longer
        // running (not another one still running). The same for copies of originals kept while editing (left when
        // quitting while editing)
        DispatchQueue.global(qos: .utility).async {
            ViewerModel.removeLeftoverShareFiles()
            OriginalFile.removeLeftoverCopies()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Quitting while editing asks whether to discard the edits, and waits while the edited copy is being written
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ViewerModel.shared.replyToTermination()
    }

    // The folder watcher only notices files added, removed or renamed. A file overwritten in place (or a copy that
    // finished after the folder was reread) changes nothing in the folder itself, so reread it when coming back to Arnuo
    func applicationDidBecomeActive(_ notification: Notification) {
        ViewerModel.shared.refreshFolder()
    }
}
