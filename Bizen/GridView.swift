import AppKit
import ImageIO
import SwiftUI

struct GridView: View {
    @ObservedObject var model: ViewerModel
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14)]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(Array(model.files.enumerated()), id: \.element) { item in
                        GridCell(url: item.element, isSelected: item.offset == model.index) {
                            model.select(item.offset)
                        }
                    }
                }
                .padding(16)
            }
            // サムネイル以外の場所（余白や、下の空きスペース）がクリックされたらグリッドを終了する。
            // サムネイル自身のタップが先に処理されるので、画像を選んだときの動作は変わらない
            .contentShape(Rectangle())
            .onTapGesture { model.showGrid = false }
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

private struct GridCell: View {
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
        let shape = RoundedRectangle(cornerRadius: 12)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                }
            }
            .background(Color.secondary.opacity(0.08))
            .clipShape(shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected ? 4 : 3))
            .contentShape(shape)
            .onHover { isHovering = $0 }
            .onTapGesture(perform: action)
            .help(url.lastPathComponent)
            .task(id: url) { thumbnail = await Thumbnailer.thumbnail(for: url) }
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
