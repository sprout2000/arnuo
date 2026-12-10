import AppKit
import SwiftUI

// MARK: - 編集画面

/// 編集画面。左に画像、右にタブごとの操作を並べる
struct EditView: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var session: EditSession
    @State private var confirmingDiscard = false
    /// タブの切り替えボタンが選んでいるタブ。ボタンが session の値を直接書き換えると、
    /// 画面を描き直している最中の変更になることがあるので、いったんここで受けて、描き直しのあとに渡す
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
                    // 中身の幅にかかわらず、左端にそろえる（中身が狭いと、真ん中に寄ってしまうため）
                    sidePanel
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .frame(width: 300)
                .background(.bar)
            }
            .disabled(session.isSaving)   // 保存している間は編集できない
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
            Picker("Edit", selection: $selectedTab) {
                ForEach(EditTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(session.isSaving)
            Spacer()
            Button("Cancel") {
                // 背景の色を選ぶ「カラー」パネルは、確認のダイアログを出す前に閉じる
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
                // 保存が終わるまで、ボタンの代わりに進み具合を出す
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                }
            } else {
                Button("Save as Copy…") { model.saveEditedCopy() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.preview == nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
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

/// 編集中の画像。「トリミングと回転」のタブでは、切り抜く範囲の枠を重ねる
private struct EditPreview: View {
    @ObservedObject var session: EditSession

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            ZStack {
                if let preview = session.preview {
                    let imageSize = CGSize(width: preview.width, height: preview.height)
                    let rect = EditLayout.fittedRect(imageSize, in: CGRect(origin: .zero, size: area).insetBy(dx: 24, dy: 24))
                    // 透明な部分（背景を削除したところなど）が分かるよう、画像の後ろに市松模様を敷く
                    Checkerboard()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                    // マークアップの線（描いている途中の線も）
                    MarkupStrokesView(session: session, imageRect: rect)
                    if session.tab == .crop {
                        CropOverlay(session: session, imageRect: rect)
                    } else if session.tab == .markup {
                        MarkupInputView(session: session, imageRect: rect)
                    }
                } else if session.failedToLoad {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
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

/// 編集画面での、画像の置き方の計算（画面の部品の外に置き、どこからでも呼べるようにする）
enum EditLayout {
    /// 領域に収まるよう縦横の比を保って縮めた（小さな画像は拡大した）、画像の位置と大きさ
    static func fittedRect(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / size.width, area.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }
}

/// 透明な部分を表す市松模様（明るいグレーと暗いグレーの正方形を交互に並べる）
private struct Checkerboard: View {
    /// 1 マスの大きさ（ポイント）
    var squareSize: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.85)))
            var dark = Path()
            let columns = Int((size.width / squareSize).rounded(.up))
            let rows = Int((size.height / squareSize).rounded(.up))
            for row in 0..<max(rows, 0) {
                for column in 0..<max(columns, 0) where (row + column) % 2 == 1 {
                    dark.addRect(CGRect(x: CGFloat(column) * squareSize, y: CGFloat(row) * squareSize,
                                        width: squareSize, height: squareSize))
                }
            }
            context.fill(dark, with: .color(Color(white: 0.65)))
        }
        .allowsHitTesting(false)
    }
}

/// 切り抜く範囲の枠。四隅（縦横の比が自由なら、辺も）をドラッグして大きさを、内側をドラッグして位置を変える
private struct CropOverlay: View {
    @ObservedObject var session: EditSession
    /// 画面上の画像の位置と大きさ
    let imageRect: CGRect

    /// ドラッグを始めたときの範囲
    @State private var dragStart: CGRect?

    /// つまむ場所（左・右・上・下のどの辺を動かすか）
    private struct Handle: Hashable {
        var left = false, right = false, top = false, bottom = false
    }

    /// いちばん小さい範囲（画像の大きさに対する割合）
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
            // 範囲の外を暗くする
            Path { path in
                path.addRect(imageRect)
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // 三分割の線と枠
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

            // 内側をドラッグして動かす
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

    /// 表示するつまみ。縦横の比を決めているときは四隅だけ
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
                let start = dragStart ?? session.settings.crop
                if dragStart == nil { dragStart = start }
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

// MARK: - マークアップ

/// 画面上でのマークアップの位置の換算（切り抜く前の画像に対する割合 ⇔ 画面の座標）
struct MarkupMapping {
    /// 画面上の画像の位置と大きさ
    let imageRect: CGRect
    /// 表示している画像が、切り抜く前の画像のどの範囲か
    let crop: CGRect

    func viewPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + (p.x - crop.minX) / crop.width * imageRect.width,
                y: imageRect.minY + (p.y - crop.minY) / crop.height * imageRect.height)
    }

    func imagePoint(_ v: CGPoint) -> CGPoint {
        CGPoint(x: crop.minX + (v.x - imageRect.minX) / imageRect.width * crop.width,
                y: crop.minY + (v.y - imageRect.minY) / imageRect.height * crop.height)
    }

    /// 切り抜く前の画像の長い辺の、画面上の長さ
    var longestSide: CGFloat {
        max(imageRect.width / crop.width, imageRect.height / crop.height)
    }
}

extension EditSession {
    /// 表示している画像が、切り抜く前の画像のどの範囲か（「トリミングと回転」のタブでは全体）
    var displayedCrop: CGRect {
        tab == .crop ? CGRect(x: 0, y: 0, width: 1, height: 1) : settings.crop
    }
}

/// マークアップの線を、画像の上に重ねて描く
private struct MarkupStrokesView: View {
    @ObservedObject var session: EditSession
    let imageRect: CGRect

    var body: some View {
        let mapping = MarkupMapping(imageRect: imageRect, crop: session.displayedCrop)
        let strokes = session.settings.strokes + (session.currentStroke.map { [$0] } ?? [])
        Canvas { context, _ in
            context.clip(to: Path(imageRect))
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

/// 「マークアップ」のタブで、画像の上をドラッグして線を描く（消しゴムなら消す）
private struct MarkupInputView: View {
    @ObservedObject var session: EditSession
    let imageRect: CGRect

    var body: some View {
        let mapping = MarkupMapping(imageRect: imageRect, crop: session.displayedCrop)
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: imageRect.width, height: imageRect.height)
            .position(x: imageRect.midX, y: imageRect.midY)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        // 描きはじめたら「カラー」パネルを閉じる（選んだ色はそのまま使う。開いていなければ何もしない）
                        ColorPanel.shared.close()
                        session.drawMarkup(at: mapping.imagePoint(value.location))
                    }
                    .onEnded { _ in session.endMarkup() }
            )
            .onHover { inside in
                if inside { NSCursor.crosshair.push() } else { NSCursor.pop() }
            }
    }
}
