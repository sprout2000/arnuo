import AppKit
import ImageIO

/// 画像の実寸（ピクセル数）を調べる。
/// 情報の表示・保存とサイズ変更・スワイプの先読みで同じ値になるよう、ここにまとめる
enum ImageSize {
    /// 見た目どおりの幅と高さ（EXIF の向きを反映したピクセル数）。
    /// ICO・ICNS は、中に入っている画像のうちいちばん大きいもの（表示に使う画像と同じ）。
    /// ImageIO で読めない形式（SVG など）は、NSImage で読んで求める
    nonisolated static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        pixelSize(of: url, source: CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    /// すでに開いた ImageIO の読み口（source）を使って求める（同じファイルを何度も開かないように）。
    /// source が nil なら、ImageIO で読めない形式として NSImage で読む
    nonisolated static func pixelSize(of url: URL, source: CGImageSource?) -> (width: Int, height: Int)? {
        if let source, let size = propertiesSize(of: source, url: url) { return size }
        guard let image = NSImage(contentsOf: url) else { return nil }
        return representationsSize(of: image)
    }

    /// ファイルの先頭の情報だけから求める（画像そのものは読まないので速い）。ImageIO で読めない形式は nil
    nonisolated static func propertiesSize(of url: URL) -> (width: Int, height: Int)? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { propertiesSize(of: $0, url: url) }
    }

    /// すでに開いた ImageIO の読み口（source）の、先頭の情報から求める
    nonisolated static func propertiesSize(of source: CGImageSource, url: URL) -> (width: Int, height: Int)? {
        guard CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(
                  source, Thumbnailer.largestImageIndex(of: source, url: url), nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return oriented(width: w, height: h, orientation: props[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    /// 見た目どおりの幅と高さ。EXIF の向き（1〜8）が 90° 回転（5〜8）なら、幅と高さを入れ替える
    nonisolated static func oriented(width: Int, height: Int, orientation: Int) -> (width: Int, height: Int) {
        (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// NSImage の実寸。入っている画像のいちばん大きいピクセル数。
    /// ピクセル数を持たないもの（SVG などのベクター画像）は、ポイントの大きさ
    nonisolated static func representationsSize(of image: NSImage) -> (width: Int, height: Int)? {
        var w = 0, h = 0
        for rep in image.representations {
            w = max(w, rep.pixelsWide)
            h = max(h, rep.pixelsHigh)
        }
        if w > 0, h > 0 { return (w, h) }
        return image.size.integerPixelSize
    }
}

/// 拡張子による画像の形式の分け方
enum ImageFormat {
    /// ImageIO ではなく NSImage で読む形式。
    /// GIF はコマ送りに NSBitmapImageRep が要り、SVG は ImageIO で扱えず、
    /// ICO・ICNS は中に入っている複数の大きさから NSImage が合うものを選ぶ
    nonisolated static let decodedWithNSImage: Set<String> = ["gif", "svg", "ico", "icns"]
    /// 1 つのファイルに複数の大きさの画像が入っている形式（アイコン）
    nonisolated static let multiSizeIcon: Set<String> = ["ico", "icns"]
}

extension CanvasView.DecodedImage {
    /// 処理（保存・コピー・編集など）に使う CGImage。
    /// ImageIO で読んだものはそのまま使い、NSImage で読んだもの（GIF・SVG・ICO・ICNS）は実寸（size）で描いて作る
    /// （ICO・ICNS は、中に入っている画像のうちいちばん大きいものの大きさになる）
    var processingImage: CGImage? {
        if let cgImage { return cgImage }
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

extension CGImage {
    /// 描くときに使う色空間。元の画像のもの（RGB 以外なら sRGB）
    var drawingColorSpace: CGColorSpace {
        (colorSpace?.model == .rgb ? colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// この画像と同じ色空間の、1 色 8 ビットのビットマップ（描き込んで新しい画像を作るため）
    func makeBitmapContext(width: Int, height: Int,
                           alpha: CGImageAlphaInfo = .premultipliedLast) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: drawingColorSpace, bitmapInfo: alpha.rawValue)
    }
}
