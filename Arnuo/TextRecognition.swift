import AppKit
import Vision

// テキストの読み取り: 画像の中の文字を、macOS の Vision で読み取る
extension ViewerModel {
    // MARK: テキストの読み取り

    /// 表示中の画像の文字を読み取り、パネルに出す
    func recognizeTextInCurrentImage() {
        guard canExport, let url = currentURL else { return }
        textRecognitionTarget = TextRecognitionTarget(url: url, quarterTurns: currentRotation)
    }

    /// 画像の中の文字を読み取る（macOS の Vision を使う。処理は Mac の中で行う）。1 行ずつの文字の並び
    nonisolated static func recognizeText(in url: URL, quarterTurns: Int) -> [String] {
        guard let image = decodedImage(at: url, quarterTurns: quarterTurns, maxPixel: 4096) else { return [] }
        return TextRecognizer.recognize(in: image)
    }
}

/// 「テキストの読み取り」のパネルに出す画像
struct TextRecognitionTarget: Identifiable {
    let id = UUID()
    let url: URL
    let quarterTurns: Int
}

/// 画像の中の文字を読み取る（Live Text と同じ、macOS の Vision の文字認識）
enum TextRecognizer {
    /// 読み取った文字。1 行ずつ、上から順に並べる
    static func recognize(in image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        // 使っている言語を優先し、日本語と英語も読めるようにする（Vision が対応している言語だけ）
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
        // Vision の位置は左下が原点。上の行から順に、同じ高さなら左から並べる
        let observations = (request.results ?? []).sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > min(a.boundingBox.height, b.boundingBox.height) / 2 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return observations.compactMap { $0.topCandidates(1).first?.string }
    }
}
