import AppKit
import ImageIO
import SwiftUI

/// ウィンドウ下部に横並びで表示するサムネイル一覧
struct ThumbnailStrip: View {
    @ObservedObject var model: ViewerModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(model.files.enumerated()), id: \.element) { item in
                        ThumbnailCell(url: item.element, isSelected: item.offset == model.index) {
                            model.select(item.offset)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                // マウスホイールの縦回転を横スクロールに変換する
                .background(HorizontalWheelScroller())
            }
            .frame(height: 104)
            .onAppear {
                DispatchQueue.main.async { scrollToSelection(proxy, animated: false) }
            }
            .onChange(of: model.index) {
                scrollToSelection(proxy, animated: true)
            }
        }
    }

    /// 選択中の画像をなるべく中央に表示
    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let url = model.currentURL else { return }
        if animated {
            withAnimation { proxy.scrollTo(url, anchor: .center) }
        } else {
            proxy.scrollTo(url, anchor: .center)
        }
    }
}

private struct ThumbnailCell: View {
    let url: URL
    let isSelected: Bool
    let action: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovering = false

    private var borderColor: Color {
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
            .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected ? 3 : 2))
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: action)
            .help(url.lastPathComponent)
            .task(id: url) { thumbnail = await Thumbnailer.thumbnail(for: url) }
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
        private var monitor: Any?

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
        }

        deinit { removeMonitor() }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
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

enum Thumbnailer {
    private static let cache = NSCache<NSURL, NSImage>()

    static func thumbnail(for url: URL, maxPixel: CGFloat = 400) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let image: NSImage? = await Task.detached(priority: .utility) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return NSImage(contentsOf: url)   // SVG など ImageIO で扱えない形式
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}
