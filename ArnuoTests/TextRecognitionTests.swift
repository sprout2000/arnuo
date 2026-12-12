import CoreGraphics
import Testing
@testable import Arnuo

/// The reading order of recognized text and the languages used for recognition
@Suite("Text recognition")
struct TextRecognitionTests {
    @Test("Lines are read from the top, left to right, even when slightly tilted or of mixed sizes")
    func readingOrder() {
        // Vision's origin is at the bottom left
        let boxes = [
            CGRect(x: 0.5, y: 0.80, width: 0.4, height: 0.10),   // Top line, right (a little higher)
            CGRect(x: 0.1, y: 0.50, width: 0.3, height: 0.05),   // Second line, left
            CGRect(x: 0.0, y: 0.78, width: 0.4, height: 0.10),   // Top line, left (a little lower)
            CGRect(x: 0.6, y: 0.51, width: 0.3, height: 0.05),   // Second line, right
            CGRect(x: 0.3, y: 0.775, width: 0.1, height: 0.02)   // A small word on the top line, in the middle
        ]
        #expect(TextRecognizer.readingOrder(boxes) == [2, 4, 0, 1, 3])
    }

    @Test("Traditional Chinese is matched to Traditional Chinese, not to the first Chinese")
    func recognitionLanguage() {
        let supported = ["en-US", "ja-JP", "zh-Hans", "zh-Hant", "ko-KR"]
        #expect(TextRecognizer.recognitionLanguage(for: "zh-Hant-TW", supported: supported) == "zh-Hant")
        #expect(TextRecognizer.recognitionLanguage(for: "zh-Hans-CN", supported: supported) == "zh-Hans")
        #expect(TextRecognizer.recognitionLanguage(for: "zh-HK", supported: supported) == "zh-Hant")
        #expect(TextRecognizer.recognitionLanguage(for: "en-GB", supported: supported) == "en-US")
        #expect(TextRecognizer.recognitionLanguage(for: "ja-JP", supported: supported) == "ja-JP")
        #expect(TextRecognizer.recognitionLanguage(for: "fi-FI", supported: supported) == nil)
    }
}
