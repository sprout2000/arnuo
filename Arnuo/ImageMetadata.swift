import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// 下部ツールバーの画像の情報と、Exif のポップオーバーに出す情報を読み取る

/// （テストから使えるよう internal にしている）
struct ImageInfo {
    /// 形式の名前（例: PNG、JPEG、HEIC）。下部ツールバーに表示する
    let format: String
    /// Finder の「種類」と同じ表記（例: PNG イメージ）。システムの言語に合わせて表示される。ツールチップに使う
    let kind: String
    /// ファイルの容量（バイト）。Finder と同じく 1000 バイト = 1 KB の表記で表示する
    let fileSize: Int64?
    let pixelSize: (width: Int, height: Int)?

    static func load(_ url: URL) async -> ImageInfo {
        await Task.detached(priority: .utility) {
            // URL は読み取った値を覚えているので、上書き後の容量を読むために読み直す
            var url = url
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey])
            let kind = values?.localizedTypeDescription ?? url.pathExtension.uppercased()
            let fileSize = values?.fileSize.map(Int64.init)
            // 形式と大きさは、同じ読み口から読む（画像を切り替えるたびに、ファイルを 2 回開かないように）
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            return ImageInfo(format: formatName(of: url, source: source), kind: kind,
                             fileSize: fileSize, pixelSize: ImageSize.pixelSize(of: url, source: source))
        }.value
    }

    /// 形式の名前。中身から分かればそれを使い（拡張子と中身が違っても正しく出る）、分からなければ拡張子から決める
    static func formatName(of url: URL) -> String {
        formatName(of: url, source: CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    /// すでに開いた ImageIO の読み口（source）を使って、形式の名前を決める。source が nil なら拡張子から決める
    static func formatName(of url: URL, source: CGImageSource?) -> String {
        var ext = url.pathExtension.lowercased()
        if let source,
           let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
           let preferred = type.preferredFilenameExtension {
            ext = preferred.lowercased()
        }
        switch ext {
        case "jpg", "jpeg", "jfif", "jpe": return "JPEG"
        case "jxl": return "JPEG XL"
        case "jp2", "j2k", "jpf", "jpx": return "JPEG 2000"
        case "tif", "tiff": return "TIFF"
        default: return ext.uppercased()
        }
    }
}

/// （テストから使えるよう internal にしている）
/// （作ったあとは変えないので、スレッドをまたいで渡してよい）
struct ExifRow: @unchecked Sendable {
    let label: LocalizedStringKey
    let value: String

    static func load(_ url: URL) async -> [ExifRow] {
        // ImageIO の内部の処理（.default）を待つことがあるので、優先度の逆転にならないよう同じ優先度（.medium）にする
        await Task.detached(priority: .medium) { read(url) }.value
    }

    private static func read(_ url: URL) -> [ExifRow] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [] }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]

        var rows: [ExifRow] = []
        func add(_ label: LocalizedStringKey, _ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            rows.append(ExifRow(label: label, value: value))
        }

        add("Camera Maker", tiff[kCGImagePropertyTIFFMake] as? String)
        add("Camera Model", tiff[kCGImagePropertyTIFFModel] as? String)
        add("Lens", (exif[kCGImagePropertyExifLensModel] as? String) ?? (aux[kCGImagePropertyExifAuxLensModel] as? String))
        add("Date Taken", dateTaken(exif[kCGImagePropertyExifDateTimeOriginal] as? String
                                    ?? tiff[kCGImagePropertyTIFFDateTime] as? String))
        add("Exposure Time", (exif[kCGImagePropertyExifExposureTime] as? Double).map(exposure))
        add("F-Number", (exif[kCGImagePropertyExifFNumber] as? Double).map { "f/" + number($0, digits: 1) })
        add("ISO", (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map { "ISO \($0)" })
        add("Focal Length", (exif[kCGImagePropertyExifFocalLength] as? Double).map { number($0, digits: 1) + " mm" })
        if let flash = exif[kCGImagePropertyExifFlash] as? Int {
            // ビット 0 が 1 ならフラッシュが発光した
            add("Flash", flash & 1 == 1 ? String(localized: "Fired") : String(localized: "Did not fire"))
        }
        add("Software", tiff[kCGImagePropertyTIFFSoftware] as? String)
        add("Location", location(gps))
        if let altitude = gps[kCGImagePropertyGPSAltitude] as? Double {
            let below = (gps[kCGImagePropertyGPSAltitudeRef] as? Int) == 1   // 1 = 海面より下
            add("Altitude", number(below ? -altitude : altitude, digits: 1) + " m")
        }
        return rows
    }

    /// "2024:05:01 12:34:56" 形式の日時を、システムの言語に合わせた表記にする
    private static func dateTaken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = parser.date(from: raw) else { return raw }
        return date.formatted(date: .long, time: .standard)
    }

    /// 1 秒未満は「1/250 s」のような分数で表す
    static func exposure(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds < 1 {
            // 極端に小さい値（壊れた EXIF など）では分母が整数に収まらないので、表示しない
            guard let denominator = Int(exactly: (1 / seconds).rounded()) else { return "" }
            return "1/\(denominator) s"
        }
        return number(seconds, digits: 1) + " s"
    }

    private static func location(_ gps: [CFString: Any]) -> String? {
        guard let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String ?? "N"
        let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String ?? "E"
        return String(format: "%.5f° %@, %.5f° %@", lat, latRef, lon, lonRef)
    }

    /// 小数点以下の不要な 0 を省いた数値（例: 2.0 → "2"、2.80 → "2.8"）
    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)))
    }
}
