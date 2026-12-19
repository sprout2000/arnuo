import AppKit
import SwiftUI

// MARK: - Editor

/// The editor: the image on the left, the controls for each tab on the right
struct EditView: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var session: EditSession
    @State private var confirmingDiscard = false
    /// The tab chosen in the tab picker. If the picker wrote session's value directly, the change could happen
    /// while the view is being updated, so it's received here first and passed on after the update
    @State private var selectedTab: EditTab

    init(model: ViewerModel, session: EditSession) {
        self.model = model
        self.session = session
        _selectedTab = State(initialValue: session.tab)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                EditPreview(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView {
                    // Align to the leading edge regardless of the content's width (narrow content would otherwise be centered)
                    sidePanel
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .frame(width: 300)
                .background(.bar)
            }
            .disabled(session.isSaving)   // No editing while saving
        }
        .onChange(of: selectedTab) { _, tab in
            if session.tab != tab { session.tab = tab }
        }
        .onChange(of: session.tab) { _, tab in
            if selectedTab != tab { selectedTab = tab }
        }
        .confirmationDialog("Discard your edits?", isPresented: $confirmingDiscard) {
            Button("Discard", role: .destructive) { model.endEditing() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Reset") { session.reset() }
                .disabled(!session.hasChanges || session.isSaving)
            Spacer()
            // Show the tab names, or only icons when the window is too narrow for them (long languages in a small window)
            ViewThatFits(in: .horizontal) {
                tabPicker(iconsOnly: false)
                tabPicker(iconsOnly: true)
            }
            .disabled(session.isSaving)
            Spacer()
            Button("Cancel") {
                // Close the Colors panel for the background color before showing the confirmation dialog
                ColorPanel.shared.close()
                if session.hasChanges {
                    confirmingDiscard = true
                } else {
                    model.endEditing()
                }
            }
            .keyboardShortcut(.cancelAction)
            .disabled(session.isSaving)
            if session.isSaving {
                // Show the progress instead of the buttons until saving finishes
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                }
            } else {
                Button("Save as Copy…") { model.saveEditedCopy() }
                    .buttonStyle(.borderedProminent)
                    // Also while the subject is still being found for a background change
                    .disabled(session.preview == nil || session.isWaitingForSubject)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// The picker for the editor's tabs, with names or with icons only (the name is then shown as a tooltip)
    private func tabPicker(iconsOnly: Bool) -> some View {
        Picker("Edit", selection: $selectedTab) {
            ForEach(EditTab.allCases) { tab in
                Group {
                    if iconsOnly {
                        Label(tab.title, systemImage: tab.systemImage)
                            .labelStyle(.iconOnly)
                            .help(tab.title)
                    } else {
                        Text(tab.title)
                    }
                }
                .tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private var sidePanel: some View {
        switch session.tab {
        case .crop: CropPanel(session: session)
        case .adjust: AdjustPanel(session: session)
        case .filter: FilterPanel(session: session)
        case .markup: MarkupPanel(session: session)
        case .background: BackgroundPanel(session: session)
        }
    }
}

/// The image being edited. On the Crop & Rotate tab, the crop frame is drawn over it
private struct EditPreview: View {
    @ObservedObject var session: EditSession

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            ZStack {
                if let preview = session.preview {
                    let imageSize = CGSize(width: preview.width, height: preview.height)
                    let rect = EditLayout.fittedRect(imageSize, in: CGRect(origin: .zero, size: area).insetBy(dx: 24, dy: 24))
                    // Put a checkerboard behind the image so transparent areas (e.g. a removed background) are visible
                    Checkerboard()
                        .allowsHitTesting(false)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    // The image and the markup strokes (including the one being drawn)
                    MarkupStrokesView(session: session, image: preview, imageRect: rect)
                    if session.tab == .crop {
                        // Not until the preview is drawn uncropped and turned as the edits are (right after rotating or flipping,
                        // the frame would be placed on the previous preview, and a drag would give the wrong crop).
                        // Straightening doesn't hide it (its grid helps line up the horizon while dragging)
                        if session.isPreviewUncropped, session.isPreviewTurned {
                            CropOverlay(session: session, imageRect: rect)
                        }
                    } else if session.tab == .markup, session.isPreviewOriented {
                        // Not until the preview is turned as the edits are (strokes would land in the wrong place)
                        MarkupInputView(session: session, imageRect: rect)
                    }
                } else if session.failedToLoad {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                        // Say what it means rather than the symbol's name
                        .accessibilityLabel("This file can’t be opened")
                } else {
                    ProgressView()
                }
            }
            .frame(width: area.width, height: area.height)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipped()
    }
}

/// Layout calculations for the image in the editor (outside the views, so they can be called from anywhere)
enum EditLayout {
    /// The position and size of the image, scaled to fit the area keeping its aspect ratio (small images are enlarged)
    static func fittedRect(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / size.width, area.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }
}

/// A checkerboard that shows transparent areas (alternating light and dark squares)
struct Checkerboard: View {
    /// The size of one square (points)
    var squareSize: CGFloat = 8
    /// The light and dark squares' gray levels
    var light: Double = 0.85
    var dark: Double = 0.65

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: light)))
            var darkSquares = Path()
            let columns = Int((size.width / squareSize).rounded(.up))
            let rows = Int((size.height / squareSize).rounded(.up))
            for row in 0..<max(rows, 0) {
                for column in 0..<max(columns, 0) where (row + column) % 2 == 1 {
                    darkSquares.addRect(CGRect(x: CGFloat(column) * squareSize, y: CGFloat(row) * squareSize,
                                               width: squareSize, height: squareSize))
                }
            }
            context.fill(darkSquares, with: .color(Color(white: dark)))
        }
    }
}

/// The crop frame. Drag the corners (and the edges when the ratio is free) to resize, and the inside to move it
private struct CropOverlay: View {
    @ObservedObject var session: EditSession
    /// The position and size of the image on screen
    let imageRect: CGRect

    /// Where the drag began and the crop rectangle at that time.
    /// A new drag is told apart by its start location, so a drag that was cancelled without ending
    /// (e.g. by switching to another app) doesn't leave an old rectangle behind for the next drag
    @State private var dragStart: (location: CGPoint, crop: CGRect)?

    /// What is being dragged (which of the left, right, top and bottom edges move)
    private struct Handle: Hashable {
        var left = false, right = false, top = false, bottom = false
    }

    /// The smallest crop rectangle (relative to the image size)
    static let minimumSize = EditRenderer.minimumCropSize

    private var cropRect: CGRect {
        let c = session.settings.crop
        return CGRect(x: imageRect.minX + c.minX * imageRect.width,
                      y: imageRect.minY + c.minY * imageRect.height,
                      width: c.width * imageRect.width,
                      height: c.height * imageRect.height)
    }

    var body: some View {
        let rect = cropRect
        ZStack {
            // Darken outside the crop rectangle
            Path { path in
                path.addRect(imageRect)
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // Rule-of-thirds lines and the frame
            Path { path in
                for i in 1...2 {
                    let x = rect.minX + rect.width * CGFloat(i) / 3
                    let y = rect.minY + rect.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: rect.minY))
                    path.addLine(to: CGPoint(x: x, y: rect.maxY))
                    path.move(to: CGPoint(x: rect.minX, y: y))
                    path.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.5)
            .allowsHitTesting(false)

            Rectangle()
                .path(in: rect)
                .stroke(Color.white, lineWidth: 1.5)
                .allowsHitTesting(false)

            // Drag the inside to move it
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: max(rect.width - 24, 1), height: max(rect.height - 24, 1))
                .position(x: rect.midX, y: rect.midY)
                .gesture(dragGesture(nil))

            ForEach(handles, id: \.self) { handle in
                handleView(handle)
                    .position(position(of: handle, in: rect))
                    .gesture(dragGesture(handle))
            }
        }
    }

    /// The handles to show. Only the corners when an aspect ratio is chosen
    private var handles: [Handle] {
        var result = [
            Handle(left: true, top: true), Handle(right: true, top: true),
            Handle(left: true, bottom: true), Handle(right: true, bottom: true)
        ]
        if session.currentCropRatio == nil {
            result += [Handle(left: true), Handle(right: true), Handle(top: true), Handle(bottom: true)]
        }
        return result
    }

    private func position(of handle: Handle, in rect: CGRect) -> CGPoint {
        let x = handle.left ? rect.minX : handle.right ? rect.maxX : rect.midX
        let y = handle.top ? rect.minY : handle.bottom ? rect.maxY : rect.midY
        return CGPoint(x: x, y: y)
    }

    private func handleView(_ handle: Handle) -> some View {
        let isCorner = (handle.left || handle.right) && (handle.top || handle.bottom)
        let horizontal = handle.top || handle.bottom
        return RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: isCorner ? 14 : (horizontal ? 24 : 5), height: isCorner ? 14 : (horizontal ? 5 : 24))
            .shadow(color: .black.opacity(0.4), radius: 1)
            .frame(width: 30, height: 30)
            .contentShape(Rectangle())
    }

    private func dragGesture(_ handle: Handle?) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if dragStart?.location != value.startLocation {
                    dragStart = (value.startLocation, session.settings.crop)
                }
                let start = dragStart?.crop ?? session.settings.crop
                guard imageRect.width > 0, imageRect.height > 0 else { return }
                let dx = value.translation.width / imageRect.width
                let dy = value.translation.height / imageRect.height
                if let handle {
                    session.settings.crop = EditRenderer.resizedCrop(
                        start, left: handle.left, right: handle.right, top: handle.top, bottom: handle.bottom,
                        dx: dx, dy: dy, ratio: session.currentCropRatio, imageAspect: session.geometryAspect,
                        minimum: Self.minimumSize)
                } else {
                    var moved = start.offsetBy(dx: dx, dy: dy)
                    moved.origin.x = min(max(moved.minX, 0), 1 - moved.width)
                    moved.origin.y = min(max(moved.minY, 0), 1 - moved.height)
                    session.settings.crop = moved
                }
            }
            .onEnded { _ in dragStart = nil }
    }
}

// MARK: - Markup

/// Converts markup positions on screen (relative to the uncropped image ⇔ screen coordinates)
struct MarkupMapping {
    /// The position and size of the image on screen
    let imageRect: CGRect
    /// Which part of the uncropped image is shown
    let crop: CGRect

    func viewPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + (p.x - crop.minX) / crop.width * imageRect.width,
                y: imageRect.minY + (p.y - crop.minY) / crop.height * imageRect.height)
    }

    func imagePoint(_ v: CGPoint) -> CGPoint {
        CGPoint(x: crop.minX + (v.x - imageRect.minX) / imageRect.width * crop.width,
                y: crop.minY + (v.y - imageRect.minY) / imageRect.height * crop.height)
    }

    /// The on-screen length of the long side of the uncropped image
    var longestSide: CGFloat {
        max(imageRect.width / crop.width, imageRect.height / crop.height)
    }
}

extension EditSession {
    /// Which part of the uncropped image the preview shows (the whole image on the Crop & Rotate tab).
    /// Right after cropping, the preview may still show the previous crop, so markup follows the preview
    var displayedCrop: CGRect {
        previewGeometry?.crop ?? currentGeometry.crop
    }
}

/// Draws the image and the markup strokes over it.
/// The image is drawn in the same canvas, so the highlighter multiplies with the photo as in the saved copy
/// (in a canvas of its own, it would blend only with the canvas's transparent background and look like a plain tint)
private struct MarkupStrokesView: View {
    @ObservedObject var session: EditSession
    let image: CGImage
    let imageRect: CGRect

    var body: some View {
        let mapping = MarkupMapping(imageRect: imageRect, crop: session.displayedCrop)
        let strokes = session.settings.strokes + (session.currentStroke.map { [$0] } ?? [])
        Canvas { context, _ in
            context.clip(to: Path(imageRect))
            context.draw(Image(decorative: image, scale: 1).interpolation(.high), in: imageRect)
            for stroke in strokes where !stroke.points.isEmpty {
                var path = Path()
                let points = stroke.points.map(mapping.viewPoint)
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
                if points.count == 1 { path.addLine(to: points[0]) }
                var layer = context
                layer.blendMode = stroke.tool == .highlighter ? .multiply : .normal
                layer.stroke(path, with: .color(stroke.color.color.opacity(stroke.opacity)),
                             style: StrokeStyle(lineWidth: max(1, CGFloat(stroke.width) * mapping.longestSide),
                                                lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
    }
}

/// On the Markup tab, drag over the image to draw (or erase with the eraser)
private struct MarkupInputView: View {
    @ObservedObject var session: EditSession
    let imageRect: CGRect
    /// Whether the crosshair pointer has been pushed (so it's popped exactly once)
    @State private var showsCrosshair = false
    /// Where the current drag began. A new drag is told apart by its start location, so a drag that was cancelled
    /// without ending (e.g. by switching to another app) doesn't join the next stroke to it with a line
    @State private var strokeStart: CGPoint?

    var body: some View {
        let mapping = MarkupMapping(imageRect: imageRect, crop: session.displayedCrop)
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: imageRect.width, height: imageRect.height)
            .position(x: imageRect.midX, y: imageRect.midY)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // Close the Colors panel when drawing starts (the chosen color stays; does nothing if it isn't open)
                        ColorPanel.shared.close()
                        if strokeStart != value.startLocation {
                            session.endMarkup()   // Finish a stroke left over from a cancelled drag
                            strokeStart = value.startLocation
                        }
                        session.drawMarkup(at: mapping.imagePoint(value.location))
                    }
                    .onEnded { _ in
                        session.endMarkup()
                        strokeStart = nil
                    }
            )
            .onHover { inside in setCrosshair(inside) }
            // When the editor closes or the tab changes with the pointer over the image, no hover end arrives,
            // so restore the pointer here (otherwise the crosshair stays over the viewer)
            .onDisappear { setCrosshair(false) }
    }

    private func setCrosshair(_ shows: Bool) {
        guard shows != showsCrosshair else { return }
        showsCrosshair = shows
        if shows { NSCursor.crosshair.push() } else { NSCursor.pop() }
    }
}
