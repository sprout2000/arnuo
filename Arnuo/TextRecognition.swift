import AppKit
import Vision

// Text recognition: reads the text in an image with macOS's Vision framework
extension ViewerModel {
    // MARK: Text recognition

    /// Recognizes the text in the current image and shows it in a panel
    func recognizeTextInCurrentImage() {
        guard canExport, let url = currentURL else { return }
        callOffSlideshowStart()
        textRecognitionTarget = TextRecognitionTarget(url: url, quarterTurns: currentRotation)
    }

    /// Recognizes the text in an image (with macOS's Vision, on the Mac). The text, one line per element
    nonisolated static func recognizeText(in url: URL, quarterTurns: Int) -> [String] {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 4096) else { return [] }
        return TextRecognizer.recognizeShowingTransparency(in: image)
    }
}

/// The image to show in the Recognize Text panel
struct TextRecognitionTarget: Identifiable {
    let id = UUID()
    let url: URL
    let quarterTurns: Int
}

/// Recognizes the text in an image (Vision's text recognition, the same technology as Live Text)
enum TextRecognizer {
    /// The recognized text of an image that may have transparent areas. Vision ignores alpha, so transparent pixels
    /// read as black and dark text on a transparent background (a logo, a UI asset) would vanish. The image is
    /// laid on white first; if nothing is found there, on black (for light text on a transparent background).
    /// An opaque image is read once, as it is (photos often have an alpha channel after being scaled or rotated)
    static func recognizeShowingTransparency(in image: CGImage) -> [String] {
        guard image.hasTransparentPixels else { return recognize(in: image) }
        if let onWhite = image.flattened(onGray: 1) {
            let lines = recognize(in: onWhite)
            if !lines.isEmpty { return lines }
        }
        return image.flattened(onGray: 0).map(recognize(in:)) ?? []
    }

    /// The recognized text, one line per element, from top to bottom
    static func recognize(in image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        // Prefer the user's languages, and also read Japanese and English (only languages Vision supports)
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        var languages: [String] = []
        for language in Locale.preferredLanguages + ["ja-JP", "en-US", "zh-Hans", "zh-Hant", "ko-KR"] {
            if let match = recognitionLanguage(for: language, supported: supported), !languages.contains(match) {
                languages.append(match)
            }
        }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let results = request.results ?? []
        return readingOrder(results.map(\.boundingBox)).compactMap { results[$0].topCandidates(1).first?.string }
    }

    /// The language Vision supports that's closest to a preferred language: the same one, then the same language and
    /// script (zh-Hant-TW → zh-Hant), then the same language (Traditional Chinese for Taiwan, Hong Kong and Macao)
    static func recognitionLanguage(for language: String, supported: [String]) -> String? {
        if supported.contains(language) { return language }
        let parts = language.split(separator: "-").map(String.init)
        guard let code = parts.first else { return nil }
        if parts.count >= 2 {
            let scripted = code + "-" + parts[1]
            if let match = supported.first(where: { $0 == scripted || $0.hasPrefix(scripted + "-") }) { return match }
        }
        if code == "zh", let region = parts.last, ["TW", "HK", "MO"].contains(region),
           let match = supported.first(where: { $0.hasPrefix("zh-Hant") }) {
            return match
        }
        return supported.first { $0 == code || $0.hasPrefix(code + "-") }
    }

    /// The order to read the recognized lines in: from the top line, and left to right on the same line.
    /// Boxes are grouped into lines first (a box joins the line above when its middle is within the line's height,
    /// or the line's middle is within the box), so slightly tilted text or text of mixed sizes stays in order.
    /// Vision's origin is at the bottom left
    /// - Returns: The indexes of boxes in reading order
    static func readingOrder(_ boxes: [CGRect]) -> [Int] {
        let byTop = boxes.indices.sorted { boxes[$0].midY > boxes[$1].midY }
        var lines: [(indexes: [Int], band: CGRect)] = []
        for index in byTop {
            let box = boxes[index]
            if let line = lines.last,
               (line.band.minY...line.band.maxY).contains(box.midY) || (box.minY...box.maxY).contains(line.band.midY) {
                lines[lines.count - 1].indexes.append(index)
                lines[lines.count - 1].band = line.band.union(box)
            } else {
                lines.append(([index], box))
            }
        }
        return lines.flatMap { line in line.indexes.sorted { boxes[$0].minX < boxes[$1].minX } }
    }
}
