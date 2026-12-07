import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// ウィンドウ下部に横並びで表示するサムネイル一覧
struct ThumbnailStrip: View {
    @ObservedObject var model: ViewerModel

    /// サムネイルバーの高さ（サムネイル 84 ＋ 余白 16 ＋ スクロールバー）
    static let height: CGFloat = 100 + ThinScroller.thickness

    /// 中央に合わせるスクロールを頼んだ回数。新しく頼んだら、前の頼みの仕上げはしない
    @State private var scrollGeneration = 0
    /// 帯の中央にあるサムネイルの画像（ScrollView のスクロール位置）。
    /// 帯が出る前に表示中の画像を入れておくと、最初から中央に合わせた位置で表示される
    @State private var centeredURL: URL?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    let checked = Set(model.compareSelection)
                    let selectionFull = model.isCompareSelectionFull
                    ForEach(Array(model.files.enumerated()), id: \.element) { item in
                        let isChecked = checked.contains(item.element)
                        ThumbnailCell(url: item.element, modified: model.modificationDates[item.element],
                                      // 比較表示中は、表示中の画像の印（オレンジの枠）は付けない
                                      isSelected: !model.isComparing && item.offset == model.index,
                                      isChecked: isChecked,
                                      // 比較する画像を選び始めたら、すべてのサムネイルにチェックボックスを出す
                                      showsCheckbox: !checked.isEmpty,
                                      // 1 枚だけ表示しているときは、表示中の画像のサムネイルにはチェックボックスを出さない
                                      // （ほかの画像を選ぶと、表示中の画像も自動で選ばれる）
                                      hidesCheckbox: checked.isEmpty && item.offset == model.index,
                                      checkboxDisabled: !isChecked && selectionFull,
                                      onToggleCheck: { model.toggleCompare(item.element) }) {
                            let selectsImage = model.compareSelection.isEmpty
                            model.thumbnailTapped(item.offset)
                            // 表示中の画像のサムネイルを押したとき（表示する画像は変わらない）も、中央に合わせる
                            if selectsImage { scrollToSelection(proxy, animated: true) }
                        }
                    }
                }
                .scrollTargetLayout()   // サムネイルごとに、スクロール位置（centeredURL）の目印にする
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
                // マウスホイールの縦回転を横スクロールに変換し、スクロールバーを細い常時表示の形にする
                .background(HorizontalWheelScroller())
            }
            .scrollPosition(id: $centeredURL, anchor: .center)
            // サムネイル（84）＋余白（16）＋スクロールバー（ThinScroller.thickness）
            .frame(height: Self.height)
            // 帯の幅が決まったとき（ウィンドウを開いた直後）と変わったときも、表示中の画像を中央に合わせ直す。
            // 開いた直後は、まだ幅が 0 のうちに頼んだスクロールが、正しい位置にならないため
            .background(GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size.width) { scrollToSelection(proxy, animated: false) }
            })
            .onAppear {
                // 帯が画面に出る前にスクロール位置を決めておき、左の端から中央へ飛んで見えないようにする
                centeredURL = model.currentURL
                scrollToSelection(proxy, animated: false)
            }
            // 番号ではなく画像で見る（別のフォルダの画像を開いて、番号がたまたま同じだったときも動かす）
            .onChange(of: model.currentURL) {
                scrollToSelection(proxy, animated: true)
            }
        }
    }

    /// 選択中の画像をなるべく中央に表示
    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        scrollGeneration += 1
        let generation = scrollGeneration
        // ScrollView のスクロール位置の値も、表示中の画像にそろえておく
        if centeredURL != model.currentURL {
            if animated {
                withAnimation(.easeInOut(duration: 0.25)) { centeredURL = model.currentURL }
            } else {
                centeredURL = model.currentURL
            }
        }
        Task { @MainActor in
            // 表示中の画像が変わったのと同じ画面の更新の中で頼むと、SwiftUI が無視することがあるので、
            // 更新が終わってから頼む
            await Task.yield()
            guard generation == scrollGeneration, let url = model.currentURL else { return }
            if animated {
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(url, anchor: .center) }
            } else {
                proxy.scrollTo(url, anchor: .center)
            }
            // トラックパッドの慣性スクロールなどにアニメーションが負けたときや、開いた直後でサムネイルの
            // 並びがまだ整っていなかったときのために、少し待ってから中央へ合わせ直す（すでに中央なら何も動かない）
            try? await Task.sleep(for: .milliseconds(350))
            guard generation == scrollGeneration, let url = model.currentURL else { return }
            proxy.scrollTo(url, anchor: .center)
        }
    }
}

private struct ThumbnailCell: View {
    let url: URL
    /// ファイルの更新日時。変わったら（上書きされたら）サムネイルを作り直す
    let modified: Date?
    let isSelected: Bool
    /// 比較する画像として選んでいるか（チェックボックス）
    let isChecked: Bool
    /// マウスを重ねていなくても、チェックボックスを出すか（比較する画像を選んでいる間）
    let showsCheckbox: Bool
    /// チェックボックスを出さないか（1 枚だけ表示しているときの、表示中の画像）
    let hidesCheckbox: Bool
    /// チェックボックスを選べないか（比較する画像を上限まで選んでいて、この画像は選んでいないとき）
    let checkboxDisabled: Bool
    let onToggleCheck: () -> Void
    let action: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovering = false

    private var borderColor: Color {
        if isChecked { return .accentColor }            // 比較する画像として選んでいる
        if isSelected { return .orange }                // 選択中は別色
        if isHovering { return .accentColor }           // hover で色変化
        return Color.secondary.opacity(0.35)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        Color.clear
            .frame(width: 84, height: 84)
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .padding(5)
                }
            }
            .background(Color.secondary.opacity(0.08))
            .clipShape(shape)
            // 選択中と hover 中は同じ太さ（3pt）。それ以外は細い枠（2pt）
            .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected || isChecked || isHovering ? 3 : 2))
            // 右上のチェックボックス（比較する画像を選ぶ）。マウスを重ねたときと、選んでいる間に出す
            .overlay(alignment: .topTrailing) {
                if !hidesCheckbox, isHovering || isChecked || showsCheckbox {
                    CompareCheckbox(isChecked: isChecked, disabled: checkboxDisabled, action: onToggleCheck)
                        .padding(5)
                }
            }
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: action)
            .help(url.lastPathComponent)
            .task(id: ThumbnailKey(url: url, modified: modified)) {
                let image = await Thumbnailer.thumbnail(for: url, modified: modified)
                // 取り消された（見えなくなった、上書きされて作り直しが始まった）ときは書き換えない。
                // 取り消された側が遅れて nil を書き、新しいサムネイルを消してしまわないように
                guard !Task.isCancelled else { return }
                thumbnail = image
            }
    }
}

/// サムネイルの右上に出す、比較する画像を選ぶためのチェックボックス
private struct CompareCheckbox: View {
    let isChecked: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(isChecked ? Color.accentColor : Color.black.opacity(0.45))
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.white.opacity(isChecked ? 0 : 0.85), lineWidth: 1.5)
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .help("Select to Compare (up to 4 images, Esc to clear)")
        .accessibilityLabel("Select to Compare (up to 4 images, Esc to clear)")
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }
}

/// ポインターがサムネイル一覧の上にあるとき、マウスホイールの縦回転で横にスクロールさせる
///
/// SwiftUI の横向き ScrollView は縦ホイールに反応しないので、
/// 内側に置いたこのビューから外側の NSScrollView を見つけて直接スクロールする
private struct HorizontalWheelScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WheelView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WheelView: NSView {
        // deinit（メインアクターの外）から外せるよう nonisolated(unsafe) にしている
        nonisolated(unsafe) private var monitor: Any?
        nonisolated(unsafe) private var styleObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // クリックはサムネイルへ通す

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                removeMonitor()
            } else if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.handle(event) ?? event
                }
            }
            if window != nil {
                // 外側の NSScrollView ができあがってから設定する
                DispatchQueue.main.async { [weak self] in self?.configureScroller() }
                if styleObserver == nil {
                    // システム設定の「スクロールバーを表示」が変わると元に戻されるので、かけ直す
                    styleObserver = NotificationCenter.default.addObserver(
                        forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                        object: nil, queue: .main) { [weak self] _ in
                            // 通知はメインキューで届く
                            MainActor.assumeIsolated { self?.configureScroller() }
                        }
                }
            }
        }

        override func layout() {
            super.layout()
            configureScroller()
        }

        /// スクロールバーを、オーバーレイ形式で hover したときと同じ太さの細いバーにする。
        /// 一覧がはみ出すときだけ表示し、表示するときはスクロールしていなくても常に出しておく
        private func configureScroller() {
            guard let scrollView = enclosingScrollView else { return }
            if !(scrollView.horizontalScroller is ThinScroller) {
                scrollView.horizontalScroller = ThinScroller()
            }
            // オーバーレイ形式は使わない（スクロール中しか出ないため）
            if scrollView.scrollerStyle != .legacy { scrollView.scrollerStyle = .legacy }
            if !scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = true }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }   // はみ出さないときは出さない
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
            styleObserver = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window,
                  let scrollView = enclosingScrollView,
                  let documentView = scrollView.documentView else { return event }
            let point = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(point) else { return event }
            // トラックパッドの横スワイプや Shift+ホイールなど、横方向の入力はそのまま任せる
            guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }

            // 通常のマウスホイールは 1 目盛りの量が小さいので拡大する
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 20
            let clip = scrollView.contentView
            let maxX = max(0, documentView.frame.width - clip.bounds.width)
            var origin = clip.bounds.origin
            origin.x = min(max(origin.x - delta, 0), maxX)   // 下に回すと右へ進む
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            return nil
        }
    }
}

/// サムネイルの読み込みとキャッシュのキー（ファイルと更新日時の組み合わせ）
struct ThumbnailKey: Hashable {
    let url: URL
    let modified: Date?

    var cacheKey: NSString {
        "\(url.path)|\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
    }
}

/// サムネイル一覧用の細いスクロールバー
///
/// macOS のオーバーレイ形式のスクロールバーに hover したときと同じくらいの太さで、
/// 常に表示する。溝はごく薄く、つまみは角の丸い棒で描く
final class ThinScroller: NSScroller {
    /// スクロールバー全体の太さ
    static let thickness: CGFloat = 11
    /// つまみと溝の、スクロールバーの縁からの余白
    private static let inset: CGFloat = 2

    // オーバーレイ形式にならないようにする（常に表示するため）
    override class var isCompatibleWithOverlayScrollers: Bool { false }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        thickness
    }

    /// ダークモード・ライトモードが切り替わったら、つまみと溝の色を描き直す
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // 標準の背景や枠線は描かない
        drawKnobSlot(in: bounds, highlight: false)
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        let rect = slotRect.insetBy(dx: Self.inset, dy: Self.inset)
        let radius = min(rect.width, rect.height) / 2
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    override func drawKnob() {
        let rect = self.rect(for: .knob).insetBy(dx: Self.inset, dy: Self.inset)
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = min(rect.width, rect.height) / 2
        NSColor.labelColor.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }
}

enum Thumbnailer {
    /// ICO・ICNS は 1 つのファイルに複数の大きさの画像が入っていて、先頭が小さい画像のことがある。
    /// いちばん大きい画像の番号を返す（それ以外の形式は先頭の 0）
    static func largestImageIndex(of source: CGImageSource, url: URL) -> Int {
        guard ImageFormat.multiSizeIcon.contains(url.pathExtension.lowercased()) else { return 0 }
        var best = 0
        var bestArea = 0
        for i in 0..<CGImageSourceGetCount(source) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int else { continue }
            if w * h > bestArea {
                bestArea = w * h
                best = i
            }
        }
        return best
    }

    /// サムネイルの長い辺のピクセル数。
    /// 一覧のサムネイルは 84pt 角（画像の部分は余白を除いて 74pt）なので、Retina でも 200 ピクセルあれば足りる
    static let defaultMaxPixel: CGFloat = 200

    /// サムネイルの保存先。使うメモリの合計に上限を設け、超えたら古いものから捨てる
    /// （200 ピクセルのサムネイルなら 1 枚およそ 0.1〜0.16 MB なので、1,000 枚以上を保存できる）
    /// NSCache は複数のスレッドから使っても安全なので、nonisolated(unsafe) にしている
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 * 1024 * 1024   // 200 MB
        return cache
    }()

    /// 埋め込みの小さな画像を使わず、初めから元の画像からサムネイルを作る形式か。
    /// HEIF（HEIC を含む）・AVIF・JPEG XL は、埋め込みの画像から作ろうとすると失敗してエラーのログが出ることが多い。
    /// 失敗すると、画像をまるごと読み込む最後の手段に回ってしまい、メモリを多く使い、描くときにも時間がかかる。
    /// Photoshop（PSD）に埋め込まれた画像はとても小さく、サムネイルがぼやけるので、これも元の画像から作る
    static func makesThumbnailFromImage(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String?,
              let utType = UTType(type) else { return false }
        let fromImage = [UTType.heif, .heic]
            + ["public.avif", "public.jpeg-xl", "com.adobe.photoshop-image"].compactMap { UTType($0) }
        return fromImage.contains { utType.conforms(to: $0) }
    }

    /// 更新日時もキャッシュのキーに含め、上書きされたファイルは新しく作り直す
    static func thumbnail(for url: URL, modified: Date? = nil,
                          maxPixel: CGFloat = Thumbnailer.defaultMaxPixel) async -> NSImage? {
        let key = ThumbnailKey(url: url, modified: modified).cacheKey
        if let cached = cache.object(forKey: key) { return cached }
        // サムネイルの帯を素早くスクロールして見えなくなったものは、読み込みを始めない
        // （通り過ぎたサムネイルの読み込みが、いま見えているものより先に進まないように）
        guard !Task.isCancelled else { return nil }
        let work = Task.detached(priority: .utility) { () -> (image: NSImage, cost: Int)? in
            // 順番を待っている間に取り消されたら、読まずに終える
            guard !Task.isCancelled else { return nil }
            let options: [CFString: Any] = [
                // 写真に埋め込まれた小さな画像があればそれを使い、画像全体のデコードを避ける
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            // 元の画像から作るときの設定
            var alwaysOptions = options
            alwaysOptions[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
            alwaysOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               case let index = Thumbnailer.largestImageIndex(of: source, url: url),
               let cg = Thumbnailer.makesThumbnailFromImage(source)
                   // HEIF・AVIF・JPEG XL・PSD は、埋め込みの画像が使えない・小さすぎることが多いので、初めから元の画像から作る
                   ? CGImageSourceCreateThumbnailAtIndex(source, index, alwaysOptions as CFDictionary)
                   // それ以外は埋め込みの小さな画像を使い、失敗したら元の画像から作る
                   : CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
                       ?? CGImageSourceCreateThumbnailAtIndex(source, index, alwaysOptions as CFDictionary) {
                // メモリ上の大きさ（1 ピクセル 4 バイト）を、保存先の上限の計算に使う
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                return (image, cg.bytesPerRow * cg.height)
            }
            // SVG など ImageIO で扱えない形式。サムネイルの大きさで描いたときの量を目安にする
            guard let image = NSImage(contentsOf: url) else { return nil }
            let size = image.size
            let scale = min(1, maxPixel / max(size.width, size.height, 1))
            let cost = Int(size.width * scale) * Int(size.height * scale) * 4
            return (image, max(cost, 1))
        }
        // 呼んだ側（サムネイルの表示）が取り消されたら、裏の読み込みも取り消す
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard let result else { return nil }
        cache.setObject(result.image, forKey: key, cost: result.cost)
        return result.image
    }
}
