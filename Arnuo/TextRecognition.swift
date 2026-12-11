import AppKit
import Vision

// Text recognition: reads the text in an image with macOS's Vision framework
extension ViewerModel {
    // MARK: Text recognition

    /// Recognizes the text in the current image and shows it in a panel
    func recognizeTextInCurrentImage() {
        guard canExport, let url = currentURL else { return }
        textRecognitionTarget = TextRecognitionTarget(url: url, quarterTurns: currentRotation)
    }

    /// Recognizes the text in an image (with macOS's Vision, on the Mac). The text, one line per element
    nonisolated static func recognizeText(in url: URL, quarterTurns: Int) -> [String] {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 4096) else { return [] }
        return TextRecognizer.recognize(in: image)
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
            let match = supported.first { $0 == language }
                ?? supported.first { $0.hasPrefix(String(language.prefix(2))) }
            if let match, !languages.contains(match) { languages.append(match) }
        }
        if !languages.isEmpty { request.recognitionLanguages = languages }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        // Vision's origin is at the bottom left. Order from the top line, and left to right on the same line
        let observations = (request.results ?? []).sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > min(a.boundingBox.height, b.boundingBox.height) / 2 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return observations.compactMap { $0.topCandidates(1).first?.string }
    }
}
