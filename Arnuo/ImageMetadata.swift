import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Reads the image information for the bottom toolbar and the Exif popover

/// (internal so tests can use it)
struct ImageInfo {
    /// The format name (e.g. PNG, JPEG, HEIC), shown in the bottom toolbar
    let format: String
    /// The same wording as Kind in Finder (e.g. PNG image), in the system language. Used for the tooltip
    let kind: String
    /// The file size (bytes), shown like Finder with 1000 bytes = 1 KB
    let fileSize: Int64?
    let pixelSize: (width: Int, height: Int)?

    static func load(_ url: URL) async -> ImageInfo {
        await Task.detached(priority: .utility) {
            // URL caches the values it read, so read them again to get the size after an overwrite
            // For a symbolic link, the file it points to (the link's own size and kind would be shown otherwise)
            var url = url.resolvingSymlinksInPath()
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey])
            let kind = values?.localizedTypeDescription ?? url.pathExtension.uppercased()
            let fileSize = values?.fileSize.map(Int64.init)
            // Read the format and size from the same source (so the file isn't opened twice per image)
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            return ImageInfo(format: formatName(of: url, source: source), kind: kind,
                             fileSize: fileSize, pixelSize: ImageSize.pixelSize(of: url, source: source))
        }.value
    }

    /// The format name. Taken from the content if known (correct even if the extension doesn't match), otherwise from the extension
    static func formatName(of url: URL) -> String {
        formatName(of: url, source: CGImageSourceCreateWithURL(url as CFURL, nil))
    }

    /// Determines the format name from an already opened ImageIO source. If source is nil, from the extension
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
        case "jp2", "j2k", "jpf", "jpx", "j2c": return "JPEG 2000"
        case "hif": return "HEIF"
        case "dib": return "BMP"
        case "tif", "tiff": return "TIFF"
        default: return ext.uppercased()
        }
    }
}

/// (internal so tests can use it)
/// (not changed after it's made, so it can be passed across threads)
struct ExifRow: @unchecked Sendable {
    let label: LocalizedStringKey
    let value: String

    static func load(_ url: URL) async -> [ExifRow] {
        // It may wait on ImageIO's internal work (.default), so use the same priority (.medium) to avoid priority inversion
        await Task.detached(priority: .medium) { read(url) }.value
    }

    private static func read(_ url: URL) -> [ExifRow] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] else { return [] }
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
        // TIFF DateTime is when the file was last changed (e.g. saved by an editing app), so it isn't used as the date taken
        add("Date Taken", dateTaken(exif[kCGImagePropertyExifDateTimeOriginal] as? String
                                    ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String))
        add("Exposure Time", (exif[kCGImagePropertyExifExposureTime] as? Double).map(exposure))
        add("F-Number", (exif[kCGImagePropertyExifFNumber] as? Double).map(fNumber))
        add("ISO", (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map { "ISO \($0)" })
        add("Focal Length", (exif[kCGImagePropertyExifFocalLength] as? Double).map(focalLength))
        if let flash = exif[kCGImagePropertyExifFlash] as? Int {
            // Bit 0 set means the flash fired
            add("Flash", flash & 1 == 1 ? String(localized: "Fired") : String(localized: "Did not fire"))
        }
        add("Software", tiff[kCGImagePropertyTIFFSoftware] as? String)
        add("Location", location(gps))
        if let altitude = gps[kCGImagePropertyGPSAltitude] as? Double {
            let below = (gps[kCGImagePropertyGPSAltitudeRef] as? Int) == 1   // 1 = below sea level
            add("Altitude", number(below ? -altitude : altitude, digits: 1) + " m")
        }
        return rows
    }

    /// Formats a date like "2024:05:01 12:34:56" for the system language, showing the time as written.
    /// Exif dates have no time zone, so they're read and shown in UTC: in the system's zone, a time in the hour
    /// skipped when daylight saving time starts doesn't exist and couldn't be read. (internal so tests can call it)
    static func dateTaken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .gmt
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = parser.date(from: raw) else { return raw }
        var style = Date.FormatStyle(date: .long, time: .standard)
        style.timeZone = .gmt
        return date.formatted(style)
    }

    /// Below 1 second, shown as a fraction such as "1/250 s" when it's close to 1/n.
    /// Other times, such as 0.8 or 0.6 seconds, are shown as decimals (as a fraction they'd round to "1/1 s" or "1/2 s")
    static func exposure(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds < 1 {
            // For extremely small values (e.g. broken EXIF), the denominator doesn't fit in an integer, so don't show it
            guard let denominator = Int(exactly: (1 / seconds).rounded()), denominator > 0 else { return "" }
            if abs(1 / Double(denominator) - seconds) <= seconds * 0.05 {
                return "1/\(denominator) s"
            }
        }
        return number(seconds, digits: 1) + " s"
    }

    /// Such as "f/2.8". Lenses faster than f/1 get two decimals (f/0.95 would round to "f/1").
    /// Empty (so the row is hidden) for values no lens has: 0, which some phones write, or a placeholder such as
    /// 2147483647, which some cameras write when the lens is unknown
    static func fNumber(_ value: Double) -> String {
        guard value > 0, value < 1000 else { return "" }
        return "f/" + number(value, digits: value < 1 ? 2 : 1)
    }

    /// Such as "50 mm". Empty (so the row is hidden) for 0 or a placeholder value, as for the F-number
    static func focalLength(_ millimeters: Double) -> String {
        guard millimeters > 0, millimeters < 100_000 else { return "" }
        return number(millimeters, digits: 1) + " mm"
    }

    private static func location(_ gps: [CFString: Any]) -> String? {
        guard let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String ?? "N"
        let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String ?? "E"
        // With the language's decimal separator, like the other numbers
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5)).grouping(.never)
        return "\(lat.formatted(format))° \(latRef), \(lon.formatted(format))° \(lonRef)"
    }

    /// A number without unnecessary trailing zeros (e.g. 2.0 → "2", 2.80 → "2.8")
    static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(0...digits)))
    }
}
