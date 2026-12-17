import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    /// The window's size (content area) on first launch
    nonisolated static let defaultWindowSize = CGSize(width: 1100, height: 760)
    /// The window's minimum size (content area). Small enough to fit screens with larger text (e.g. 1024 × 640)
    nonisolated static let minimumWindowSize = CGSize(width: 960, height: 640)

    @ObservedObject var model: ViewerModel

    // Whether the Previous and Next buttons on the sides are shown (they appear when the mouse moves and fade out after a while without movement)
    @State private var navVisible = true
    @State private var navHovering = false
    @State private var navHideWork: DispatchWorkItem?
    /// Whether in full screen. In full screen, the thumbnail strip and the bottom toolbar are overlaid on the image
    @State private var isFullScreen = false
    /// Whether the bottom toolbar, shown in full screen when the pointer moves to the bottom edge, is visible
    @State private var fullScreenToolbarShown = false
    /// Whether the pointer is over the full screen bottom toolbar (it isn't hidden meanwhile)
    @State private var fullScreenToolbarHovering = false
    /// Whether the Exif popover is open from the full screen bottom toolbar (it isn't hidden meanwhile)
    @State private var fullScreenExifShown = false
    @State private var fullScreenToolbarHideWork: DispatchWorkItem?
    /// Seconds until the full screen bottom toolbar hides after the pointer leaves it
    private static let fullScreenToolbarHideDelay: TimeInterval = 2

    /// Whether the thumbnail strip is shown in full screen
    private var fullScreenThumbnailsShown: Bool {
        isFullScreen && model.showThumbnails && !model.files.isEmpty && !model.isSlideshowRunning
    }
    /// Whether the "Press Esc to exit" hint is shown right after entering full screen
    @State private var showEscHint = false
    @State private var escHintHideWork: DispatchWorkItem?
    /// The height of the top toolbar (title bar) overlaid on the image. 0 in full screen
    @State private var toolbarHeight: CGFloat = 0
    /// In a window, the combined height of the thumbnail strip and the bottom toolbar overlaid on the image
    @State private var bottomBarsHeight: CGFloat = 0

    /// On macOS 26 and later, the image extends across the whole window (under the top toolbar),
    /// and the toolbars and the thumbnail strip are overlaid (the image shows through the Liquid Glass).
    /// On macOS 14 and 15, the image fits between the toolbar and the thumbnail strip as before
    static var extendsImageUnderBars: Bool {
        if #available(macOS 26, *) { return true } else { return false }
    }

    /// The height overlaid at the top of the image (the image fits the area without it)
    private var topOverlap: CGFloat {
        Self.extendsImageUnderBars && !isFullScreen ? toolbarHeight : 0
    }
    /// The height overlaid at the bottom of the image
    private var bottomOverlap: CGFloat {
        if isFullScreen { return fullScreenThumbnailsShown ? ThumbnailStrip.height + 1 : 0 }
        return Self.extendsImageUnderBars ? bottomBarsHeight : 0
    }
    /// In a window on macOS 14 and 15, the height left below the image (for the thumbnail strip and the bottom toolbar)
    private var bottomBarsSpace: CGFloat {
        !Self.extendsImageUnderBars && !isFullScreen ? bottomBarsHeight : 0
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                if model.files.isEmpty {
                    placeholder
                        .padding(.top, topOverlap)
                        .padding(.bottom, bottomOverlap)
                } else if model.isComparing {
                    // Compare view: shows the chosen images side by side (not under the toolbars or the thumbnail strip)
                    CompareView(model: model)
                        .padding(.top, topOverlap)
                        .padding(.bottom, bottomOverlap)
                } else {
                    ImageCanvas(url: model.currentURL,
                                modified: model.currentURL.flatMap { model.modificationDates[$0] },
                                identity: model.currentURL.flatMap { model.fileIdentifiers[$0] },
                                rotation: model.currentRotation,
                                // Fit the image to the area without the toolbars and the thumbnail strip overlaid above and below
                                // (not counting the bottom toolbar that appears temporarily in full screen)
                                topInset: topOverlap,
                                bottomInset: bottomOverlap,
                                zoomLocked: model.isSlideshowRunning,
                                // Don't play animated images while hidden under the editor
                                pausesAnimation: model.isEditing,
                                model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // In full screen only, show the zoom level at the bottom center when zooming (not during a slideshow)
            .overlay(alignment: .bottom) {
                if isFullScreen, model.currentURL != nil, !model.isSlideshowRunning {
                    ScalePopup(zoom: model.zoom)
                        // Show it above the thumbnail strip and the bottom toolbar when they're visible
                        .padding(.bottom, (fullScreenThumbnailsShown ? ThumbnailStrip.height : 0)
                                 + (fullScreenToolbarShown ? 40 : 0))
                }
            }
            // After entering full screen, show how to exit for a while
            .overlay(alignment: .top) {
                Group {
                    if isFullScreen, showEscHint {
                        Label("Press Esc to exit full screen", systemImage: "escape")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
                            .padding(.top, 40)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.3), value: showEscHint)
            }
            // The buttons to move to the previous and next image float on the left and right of the image
            // (swapped in right-to-left languages; chevron.backward / forward flip their arrows too)
            .overlay {
                if model.files.count > 1, !model.isComparing {
                    HStack {
                        SideNavButton("chevron.backward", help: "Previous Image (K)",
                                      disabled: !model.canGoPrevious || model.isSlideshowRunning, onHoverChange: navHover) { model.previous() }
                        Spacer(minLength: 0)
                        SideNavButton("chevron.forward", help: "Next Image (J)",
                                      disabled: !model.canGoNext || model.isSlideshowRunning, onHoverChange: navHover) { model.next() }
                    }
                    .padding(.horizontal, 16)
                    // Place it at the vertical center of the area without the toolbars overlaid above and below
                    .padding(.top, topOverlap)
                    .padding(.bottom, bottomOverlap)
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
            // On macOS 14 and 15, end the image area above the thumbnail strip and the bottom toolbar (no overlap)
            .padding(.bottom, bottomBarsSpace)
            // On macOS 26 and later, extend it under the top toolbar
            .ignoresSafeArea(.container, edges: Self.extendsImageUnderBars ? .top : [])
            // Measure how far it extends (the top toolbar's height)
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { toolbarHeight = proxy.safeAreaInsets.top }
                    .onChange(of: proxy.safeAreaInsets.top) { toolbarHeight = proxy.safeAreaInsets.top }
            })

            // In a window, place the thumbnail strip and the bottom toolbar at the bottom of the window.
            // On macOS 26 and later they're overlaid translucently on the image; on macOS 14 and 15 they sit below it
            // (in full screen, they're overlaid by the overlay below and can be shown and hidden)
            if !isFullScreen {
                VStack(spacing: 0) {
                    // The thumbnail strip (shown or hidden with the grid button or the H key).
                    // Hidden during a slideshow, and restored when it stops
                    if model.showThumbnails, !model.files.isEmpty, !model.isSlideshowRunning {
                        BarSeparator()
                        ThumbnailStrip(model: model)
                            .background(.bar)
                    }

                    // The toolbar fixed to the bottom of the window
                    BarSeparator()
                    BottomToolbar(model: model)
                }
                // Measure the overlaid height, and fit the image to the area without it
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { bottomBarsHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { bottomBarsHeight = proxy.size.height }
                })
                .onDisappear { bottomBarsHeight = 0 }
            }
        }
        // Full screen: overlay the thumbnail strip, then the bottom toolbar, on the image.
        // The image area doesn't change size, so the zoom level doesn't change
        .overlay(alignment: .bottom) {
            if isFullScreen {
                ZStack(alignment: .bottom) {
                    fullScreenBottomBars
                    fullScreenBottomEdge
                }
            }
        }
        // Editor: overlaid on the normal view (closing it returns to the view as it was)
        .overlay {
            if let session = model.editSession {
                EditView(model: model, session: session)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: Self.minimumWindowSize.width, minHeight: Self.minimumWindowSize.height)
        // The toolbar at the top of the window (title bar)
        .toolbar {
            // Leading: Open, Rotate Right, Share, Print, Edit and More
            ToolbarItemGroup(placement: .navigation) {
                Button { model.openPanel() } label: {
                    Label("Open File", systemImage: "folder")
                }
                .help("Open File (⌘O)")
                .disabled(model.isEditing)

                // Rotation is for display only; the file isn't changed
                Button { model.rotateRight() } label: {
                    Label("Rotate Right", systemImage: "rotate.right")
                }
                .help("Rotate Right 90° (view only)")
                .disabled(model.currentURL == nil || model.isComparing || model.isEditing)

                // macOS's standard share menu (Mail, Messages, AirDrop and so on). Shares the current image.
                // When rotated on screen, shares a rotated copy (disabled until it's ready).
                // Without an image, the same button stays but is disabled (so the buttons don't shift)
                ShareLink(items: model.shareURL.map { [$0] } ?? []) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .help("Share the Current Image")
                .disabled(model.shareURL == nil || model.isEditing)

                Button { model.printCurrent() } label: {
                    Label("Print", systemImage: "printer")
                }
                .help("Print (⌘P)")
                .disabled(model.currentURL == nil || model.isSlideshowRunning || model.isComparing || model.isEditing)

                Button { model.startEditing() } label: {
                    Label("Edit", systemImage: "slider.horizontal.3")
                }
                .help("Edit Image (⌘E)")
                .disabled(!model.canExport)

                // More actions: Save As, Resize Image and Open With
                Menu {
                    ExportMenuItems(model: model)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("More")
                .disabled(!model.canExport)
            }

            // Trailing: Move to Trash
            ToolbarItem(placement: .primaryAction) {
                Button { model.moveToTrash() } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .help("Move the Current File to the Trash")
                .disabled(model.currentURL == nil || model.isSlideshowRunning || model.isComparing || model.isEditing)
            }
        }
        // While comparing, show how many images are compared
        .navigationTitle(model.isComparing
                         ? String(localized: "\(model.compareURLs.count) Images Selected")
                         : model.currentURL?.lastPathComponent ?? "Arnuo")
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
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        .sheet(isPresented: $model.showResize) { ResizeView(model: model) }
        .sheet(item: $model.textRecognitionTarget) { target in
            TextRecognitionView(target: target)
        }
        // In full screen, hide the top toolbar normally, and show it with the menu bar when the pointer moves to the top edge
        .hidesToolbarInFullScreen()
        // Use the full screen layout as soon as entering full screen starts.
        // Waiting until it finishes fits the image to the size without the toolbars first, then stretches it to fill the screen
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = true
            hideFullScreenToolbar()
            applyFullScreenPresentationOptions()
            showEscHintBriefly()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            isFullScreen = false
            hideFullScreenToolbar()
            showEscHint = false
            // Leaving full screen also ends the slideshow (full screen is already being exited)
            model.stopSlideshow(exitsFullScreen: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow) === model.viewerWindow else { return }
            restorePresentationOptions()
        }
    }

    /// Shows the "Press Esc to exit full screen" hint for 3 seconds
    private func showEscHintBriefly() {
        showEscHint = true
        escHintHideWork?.cancel()
        let work = DispatchWorkItem { showEscHint = false }
        escHintHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// After entering full screen, hides the Dock (so it doesn't cover the bottom toolbar and the thumbnail strip).
    /// On macOS 14, also hides the top toolbar automatically (on macOS 15 and later, hidesToolbarInFullScreen() does it)
    private func applyFullScreenPresentationOptions() {
        var autoHidesToolbar = true
        if #available(macOS 15, *) { autoHidesToolbar = false }
        guard let options = Self.fullScreenPresentationOptions(from: NSApp.presentationOptions,
                                                               autoHidesToolbar: autoHidesToolbar) else { return }
        NSApp.presentationOptions = options
    }

    /// After leaving full screen, shows the Dock as usual again (if the system hasn't already)
    private func restorePresentationOptions() {
        let options = NSApp.presentationOptions
        guard !options.contains(.fullScreen), options.contains(.hideDock) else { return }
        NSApp.presentationOptions = Self.windowedPresentationOptions(from: options)
    }

    /// The presentation options in full screen. nil if nothing needs to change.
    /// A wrong combination stops the app with an exception, so these rules are kept:
    /// - autoHideDock and hideDock can't be used together
    /// - autoHideMenuBar and hideMenuBar need hideDock or autoHideDock
    /// - autoHideToolbar needs fullScreen and autoHideMenuBar
    static func fullScreenPresentationOptions(from options: NSApplication.PresentationOptions,
                                              autoHidesToolbar: Bool) -> NSApplication.PresentationOptions? {
        guard options.contains(.fullScreen) else { return nil }
        var result = options
        result.remove(.autoHideDock)
        result.insert(.hideDock)
        // When the menu bar is set to always hide, autoHideMenuBar can't be added, so don't hide the toolbar automatically either
        if autoHidesToolbar, !result.contains(.hideMenuBar) {
            result.insert(.autoHideMenuBar)
            result.insert(.autoHideToolbar)
        }
        return result == options ? nil : result
    }

    /// The presentation options after leaving full screen. Removes everything that hides the Dock, the menu bar and the toolbar
    static func windowedPresentationOptions(from options: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        options.subtracting([.hideDock, .autoHideDock, .hideMenuBar, .autoHideMenuBar, .autoHideToolbar, .fullScreen])
    }

    /// Shows the buttons, and fades them out after the mouse has been still for a while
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

    /// Keeps the buttons visible while the pointer is over them
    private func navHover(_ hovering: Bool) {
        navHovering = hovering
        if hovering {
            navHideWork?.cancel()
            navVisible = true
        } else {
            scheduleNavHide()
        }
    }

    // MARK: - Bottom bars in full screen

    private var fullScreenBottomBars: some View {
        VStack(spacing: 0) {
            if fullScreenThumbnailsShown {
                BarSeparator()
                ThumbnailStrip(model: model)
                    .background(.bar)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if fullScreenToolbarShown {
                BarSeparator()
                BottomToolbar(model: model, isFullScreen: true, onExifShownChange: { shown in
                    fullScreenExifShown = shown
                    if !shown { scheduleFullScreenToolbarHide() }
                })
                .onHover { hovering in
                    fullScreenToolbarHovering = hovering
                    if hovering {
                        fullScreenToolbarHideWork?.cancel()
                    } else {
                        scheduleFullScreenToolbarHide()
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: fullScreenToolbarShown)
        .animation(.easeInOut(duration: 0.2), value: fullScreenThumbnailsShown)
        // When the thumbnail strip is shown or hidden with the Thumbnails button (or the H key), hide the bottom toolbar
        .onChange(of: model.showThumbnails) { hideFullScreenToolbar() }
    }

    /// How far from the bottom edge of the screen the bottom toolbar appears (pt).
    /// Narrower while the thumbnail strip is shown, so its scroll bar (11pt from the bottom) can be used
    private static let bottomEdgeHeight: CGFloat = 16
    private static let bottomEdgeHeightOverThumbnails: CGFloat = 4

    /// Shows the bottom toolbar when the pointer comes near the bottom edge of the screen.
    /// Moving the pointer over the thumbnail strip alone doesn't show it (so the thumbnail being chosen doesn't shift)
    @ViewBuilder
    private var fullScreenBottomEdge: some View {
        if !fullScreenToolbarShown {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: fullScreenThumbnailsShown ? Self.bottomEdgeHeightOverThumbnails : Self.bottomEdgeHeight)
                .contentShape(Rectangle())
                .onHover { if $0 { showFullScreenToolbar() } }
        }
    }

    private func showFullScreenToolbar() {
        fullScreenToolbarShown = true
        scheduleFullScreenToolbarHide()
    }

    /// Hides it after a while if the pointer isn't over the toolbar and the Exif information isn't open
    private func scheduleFullScreenToolbarHide() {
        fullScreenToolbarHideWork?.cancel()
        let work = DispatchWorkItem {
            if !fullScreenToolbarHovering, !fullScreenExifShown { fullScreenToolbarShown = false }
        }
        fullScreenToolbarHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fullScreenToolbarHideDelay, execute: work)
    }

    private func hideFullScreenToolbar() {
        fullScreenToolbarHideWork?.cancel()
        fullScreenToolbarShown = false
        fullScreenToolbarHovering = false
        fullScreenExifShown = false
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
                .accessibilityHidden(true)   // Decorative: the text below says it
            Text("Drop an image here, or press ⌘O to open one")
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The zoom level shown at the bottom center in full screen when the scale changes
///
/// A small view that observes only the scale, so the whole screen isn't rebuilt while zooming
private struct ScalePopup: View {
    @ObservedObject var zoom: ZoomState
    @State private var percent: Int?
    @State private var hideWork: DispatchWorkItem?

    var body: some View {
        Group {
            if let percent {
                Text(verbatim: "\(percent)%")
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: percent)
        // Show it when the user zooms (also when it can't zoom further).
        // Don't show it when only the scale changed (switching images, resizing the window)
        .onChange(of: zoom.userZoomCount) { show() }
        // While shown, update the number with the zoom animation and extend the time until it disappears
        .onChange(of: zoom.scale) {
            if percent != nil { show() }
        }
    }

    private func show() {
        // Truncated like the zoom level field (1e-6 corrects floating-point error)
        percent = Int(floor(zoom.scale * 100 + 1e-6))
        hideWork?.cancel()
        let work = DispatchWorkItem { percent = nil }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

/// A panel listing the current image's Exif information (the popover's content)
private struct ExifPanel: View {
    let url: URL
    /// The modification date. Reloads when another app overwrites the file
    var modified: Date?
    /// The file identifier. Reloads when another file replaces it with the same date
    var identity: UInt64?
    @State private var rows: [ExifRow]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exif Information")
                .font(.headline)
            Text(verbatim: url.lastPathComponent)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Divider()

            if let rows {
                if rows.isEmpty {
                    Text("No Exif information")
                        .foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(rows.indices, id: \.self) { i in
                            GridRow {
                                Text(rows[i].label)
                                    .foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(verbatim: rows[i].value)
                                    .textSelection(.enabled)   // The values can be copied
                            }
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(minWidth: 280, alignment: .leading)
        .task(id: ThumbnailKey(url: url, modified: modified, identity: identity)) {
            // Loading isn't cancelled with the task, so don't let a slow earlier image overwrite a newer one
            let loaded = await ExifRow.load(url)
            guard !Task.isCancelled else { return }
            rows = loaded
        }
    }
}

private extension View {
    /// In full screen, shows and hides the title bar's toolbar with the menu bar (macOS 15 and later)
    @ViewBuilder
    func hidesToolbarInFullScreen() -> some View {
        if #available(macOS 15, *) {
            self.windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }
}

/// The toolbar fixed to the bottom of the window
private struct BottomToolbar: View {
    @ObservedObject var model: ViewerModel
    /// Whether in full screen (switches the icon of the full screen button at the trailing end)
    var isFullScreen = false
    /// Called when the Exif popover opens or closes (in full screen, the toolbar isn't hidden while it's open)
    var onExifShownChange: ((Bool) -> Void)? = nil
    /// Whether the Exif popover is shown
    @State private var showExif = false
    /// The toolbar's width (used to calculate the available width so the information doesn't overlap the center button)
    @State private var barWidth: CGFloat = 0

    /// The width from the leading edge up to the information (margin 8 + buttons 34 × 2 + spacing + divider)
    private static let leadingFixedWidth: CGFloat = 8 + 34 + 4 + 34 + 4 + 13 + 4
    /// Half the center button's width, plus the margin next to it
    private static let centerClearance: CGFloat = 17 + 12

    /// The width available for the information: half the toolbar minus the button and the leading part
    private var infoMaxWidth: CGFloat {
        max(0, barWidth / 2 - Self.leadingFixedWidth - Self.centerClearance)
    }

    var body: some View {
        let noImage = model.currentURL == nil
        HStack(spacing: 4) {
            // Leading: thumbnail strip and slideshow | image format and actual size
            BarButton(model.showThumbnails ? "rectangle.split.3x1.fill" : "rectangle.split.3x1",
                      help: "Toggle Thumbnails (H)", disabled: model.files.isEmpty || model.isSlideshowRunning) { model.toggleThumbnails() }
            BarButton(model.isSlideshowRunning ? "pause.rectangle" : "play.rectangle",
                      help: model.isSlideshowRunning ? "Stop Slideshow (Esc)" : "Start Slideshow (Full Screen)",
                      disabled: model.files.count < 2 || (model.isComparing && !model.isSlideshowRunning)) {
                model.toggleSlideshow()
            }

            // Not shown while comparing, since it's unclear which image it would describe
            if let url = model.currentURL, !model.isComparing {
                BarDivider()
                ImageInfoLabel(url: url, modified: model.modificationDates[url], identity: model.fileIdentifiers[url])
                    .frame(maxWidth: infoMaxWidth, alignment: .leading)
            }

            Spacer(minLength: 16)

            // Trailing: actual size, zoom level pop-up and zoom slider (not available during a slideshow)
            let zoomDisabled = noImage || model.isSlideshowRunning
            Group {
                ActualSizeButton(model: model, zoom: model.zoom)
                ZoomLevelMenu(model: model, zoom: model.zoom)
                ZoomSlider(model: model, zoom: model.zoom)
            }
            .disabled(zoomDisabled)
            .opacity(zoomDisabled ? 0.35 : 1)

            // Trailing: enter or exit full screen (available without an image and during a slideshow;
            // exiting during a slideshow also ends it, like Esc)
            BarDivider()
            BarButton(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                      help: isFullScreen ? "Exit Full Screen (⌃⌘F)" : "Enter Full Screen (⌃⌘F)") {
                model.toggleFullScreen()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { barWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { barWidth = proxy.size.width }
        })
        // Center: Exif information. The popover opens above the button
        // (in full screen the button hides with the whole bottom toolbar, so it can't be used)
        .overlay {
            BarButton("info.circle", help: "Show Exif Information", disabled: noImage || model.isComparing) {
                showExif.toggle()
            }
                .onChange(of: showExif) {
                    onExifShownChange?(showExif)
                    model.exifShownChanged(showExif)   // To change the key handling while it's open
                }
                // Close it when Esc is pressed (the model receives the key and tells this view)
                .onChange(of: model.exifCloseRequest) { showExif = false }
                // Also report it as closed when the toolbar disappears while it's open (e.g. switching full screen)
                .onDisappear { if showExif { model.exifShownChanged(false) } }
                .popover(isPresented: $showExif, arrowEdge: .top) {
                    if let url = model.currentURL {
                        ExifPanel(url: url, modified: model.modificationDates[url], identity: model.fileIdentifiers[url])
                    }
                }
        }
        .background(.bar)
        .contentShape(Rectangle())   // Keep clicks and double-clicks on the bar from reaching the image
    }
}

/// The field that shows the current zoom level, with a pop-up to choose one
/// A button that switches between Actual Size and Fit to Window.
/// When fitted to the window it shows the Actual Size icon; otherwise the Fit to Window icon
private struct ActualSizeButton: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState

    /// Whether fitted to the window (the current scale equals the fit scale)
    private var isFitted: Bool { abs(zoom.scale - zoom.minScale) < 1e-4 }

    var body: some View {
        // Keep the same button and change only the icon (so the hover highlight isn't interrupted)
        // Fit to Window uses a magnifier icon, so it can be told apart from the Exit Full Screen button (inward arrows)
        BarButton(isFitted ? "1.magnifyingglass" : "arrow.up.left.and.down.right.magnifyingglass",
                  help: isFitted ? "Actual Size (1:1)" : "Fit to Window") {
            model.toggleActualSize()
        }
    }
}

private struct ZoomLevelMenu: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState
    private static let presets = [10, 25, 50, 75, 100, 150, 200, 300, 400]
    /// The width of the slot for the menu (wide enough for "888%" and the menu arrow)
    private static let slotWidth: CGFloat = 48

    /// Truncated like the zoom pop-up (1e-6 corrects floating-point error)
    private var percent: Int { Int(floor(zoom.scale * 100 + 1e-6)) }

    var body: some View {
        Menu {
            Button("Fit to Window") { model.resetZoom() }
            Divider()
            ForEach(Self.presets, id: \.self) { p in
                let scale = CGFloat(p) / 100
                Button {
                    model.setZoomScale(scale, animated: true)
                } label: {
                    // Check the item matching the current scale
                    if p == percent {
                        Label { Text(verbatim: "\(p)%") } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: "\(p)%")
                    }
                }
                // Scales below the fit scale and above the maximum can't be chosen
                .disabled(scale < zoom.minScale - 1e-6 || scale > zoom.maxScale + 1e-6)
            }
        } label: {
            // The width comes from the outer slot (slotWidth), so no minimum width here
            Text(verbatim: "\(percent)%")
                .font(.system(size: 12).monospacedDigit())
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .fixedSize()
        // The menu's width depends on the text (digit widths may differ, and above 100% there are more digits).
        // A changing width would shift the Actual Size button on its left, so put it in a slot wide enough for the longest, "400%",
        // aligned to the trailing edge (the slot's width doesn't change, so the button on the left doesn't move)
        .frame(width: Self.slotWidth, alignment: .trailing)
        .help("Zoom Level")
        .accessibilityLabel("Zoom Level")
    }
}

/// A horizontal slider that changes the scale
///
/// The leading end is fit to window, the trailing end the maximum (400%). Values are logarithmic so zooming in and out feel the same
private struct ZoomSlider: View {
    let model: ViewerModel
    @ObservedObject var zoom: ZoomState

    var body: some View {
        let lower = log(zoom.minScale)
        let upper = log(max(zoom.maxScale, zoom.minScale * 1.0001))
        let value = Binding<CGFloat>(
            get: { min(max(log(zoom.scale), lower), upper) },
            set: { model.setZoomScale(exp($0)) }
        )
        HStack(spacing: 6) {
            Image(systemName: "minus.magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Slider(value: value, in: lower...upper)
                .controlSize(.small)
                .frame(width: 160)
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .help("Zoom")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Zoom")
        // Read the zoom level as the toolbar shows it (by default it's the slider's logarithmic position in its range)
        .accessibilityValue(Text(verbatim: "\(Int((zoom.scale * 100).rounded()))%"))
    }
}

/// The current image's format, actual size (pixels) and file size on disk
private struct ImageInfoLabel: View {
    let url: URL
    /// Reloads the information when the file is overwritten and its modification date changes
    let modified: Date?
    /// Reloads it when another file replaces it with the same date (its file identifier changes)
    let identity: UInt64?
    @State private var info: ImageInfo?

    var body: some View {
        HStack(spacing: 12) {
            if let info {
                // Show the short format name (PNG, JPEG and so on), with Finder's Kind in the tooltip.
                // If there isn't enough room, truncate only this field at the end
                Text(verbatim: info.format)
                    .help(info.kind)
                if let size = info.pixelSize {
                    HStack(spacing: 4) {
                        Image(systemName: "photo")
                        Text(verbatim: "\(size.width) × \(size.height)")
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                    .help("Dimensions")
                    // Read as "Dimensions, 4000 × 3000" rather than the icon's name and a bare number
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Dimensions")
                    .accessibilityValue(Text(verbatim: "\(size.width) × \(size.height)"))
                }
                if let bytes = info.fileSize {
                    HStack(spacing: 4) {
                        Image(systemName: "internaldrive")
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .layoutPriority(1)
                    .help("File Size")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("File Size")
                    .accessibilityValue(Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .task(id: ThumbnailKey(url: url, modified: modified, identity: identity)) {
            // Loading isn't cancelled with the task, so don't let a slow earlier image overwrite a newer one
            let loaded = await ImageInfo.load(url)
            guard !Task.isCancelled else { return }
            info = loaded
        }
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

/// The Previous and Next buttons floating on the left and right of the image
private struct SideNavButton: View {
    let systemImage: String
    let help: LocalizedStringKey
    /// true for the button in a direction that can't go further at the first or last image, and during a slideshow (hidden)
    let disabled: Bool
    let onHoverChange: (Bool) -> Void
    let action: () -> Void
    @State private var hovering = false

    init(_ systemImage: String, help: LocalizedStringKey, disabled: Bool = false,
         onHoverChange: @escaping (Bool) -> Void = { _ in }, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
        self.disabled = disabled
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
                .contentShape(Circle())   // Keep clicks and drags on the button from reaching the image
        }
        .buttonStyle(.plain)
        .opacity(disabled ? 0 : (hovering ? 1 : 0.6))
        .allowsHitTesting(!disabled)
        // Hidden from VoiceOver too, so it doesn't offer a button that does nothing (at the first or last image, or
        // during a slideshow)
        .accessibilityHidden(disabled)
        .scaleEffect(hovering && !disabled ? 1.06 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: disabled)
        .onHover { hovering = $0; onHoverChange($0) }
        // If it's hidden while the pointer is over it, treat the pointer as gone (so the other button's fade doesn't stop)
        .onChange(of: disabled) {
            if disabled, hovering {
                hovering = false
                onHoverChange(false)
            }
        }
        // The same when it's removed under the pointer (e.g. only one image is left), so the buttons fade out again when they return
        .onDisappear {
            if hovering {
                hovering = false
                onHoverChange(false)
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The divider between the thumbnail strip and the bottom toolbar.
/// The divider itself is thin and translucent, so the bar's material is placed behind it,
/// so the image doesn't show through there like a gap when overlaid
private struct BarSeparator: View {
    var body: some View {
        Divider().background(.bar)
    }
}
