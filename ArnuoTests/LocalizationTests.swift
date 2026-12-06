import Foundation
import Testing

/// 翻訳の抜け（どれかの言語で訳がない文字列）を見つける。
/// String Catalog（Localizable.xcstrings）とソースコードを、リポジトリから直接読む
@Suite("Localization")
struct LocalizationTests {
    /// アプリが対応している言語（Info.plist の CFBundleLocalizations と同じ）
    static let languages: Set<String> = ["ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu", "id", "it", "ja", "ko", "ms", "nb", "nl", "pl", "pt", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh-Hans", "zh-Hant"]

    /// リポジトリのいちばん上のフォルダ（このファイルの 2 つ上）
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    /// String Catalog の中身（キー → 言語 → 訳）
    private func catalog() throws -> [String: [String: String]] {
        let url = Self.repository.appendingPathComponent("Arnuo/Localizable.xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        var result: [String: [String: String]] = [:]
        for (key, value) in strings {
            let entry = value as? [String: Any] ?? [:]
            // 訳さない印が付いた文字列は対象にしない
            if entry["shouldTranslate"] as? Bool == false { continue }
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            var translations: [String: String] = [:]
            for (language, localization) in localizations {
                let unit = (localization as? [String: Any])?["stringUnit"] as? [String: Any]
                translations[language] = unit?["value"] as? String ?? ""
            }
            result[key] = translations
        }
        return result
    }

    @Test("すべての文字列に、30 言語すべての訳がある")
    func everyStringIsTranslated() throws {
        let catalog = try catalog()
        #expect(!catalog.isEmpty)
        var problems: [String] = []
        for (key, translations) in catalog.sorted(by: { $0.key < $1.key }) {
            let missing = Self.languages.subtracting(translations.filter { !$0.value.isEmpty }.keys)
            if !missing.isEmpty {
                problems.append("\(key): \(missing.sorted().joined(separator: ", "))")
            }
        }
        #expect(problems.isEmpty, "訳がない文字列: \(problems.joined(separator: " / "))")
    }

    @Test("%lld や %@ などの差し込む場所が、すべての訳に同じ数だけある")
    func placeholdersMatch() throws {
        let pattern = try NSRegularExpression(pattern: "%(?:\\d+\\$)?(?:lld|ld|d|@|f|\\.\\d+f)")
        func placeholders(_ text: String) -> [String] {
            let range = NSRange(text.startIndex..., in: text)
            return pattern.matches(in: text, range: range).compactMap { match in
                Range(match.range, in: text).map { String(text[$0]).replacingOccurrences(
                    of: "\\d+\\$", with: "", options: .regularExpression) }
            }.sorted()
        }
        var problems: [String] = []
        for (key, translations) in try catalog() {
            let expected = placeholders(key)
            for (language, value) in translations where placeholders(value) != expected {
                problems.append("\(key) [\(language)]")
            }
        }
        #expect(problems.isEmpty, "差し込む場所が合わない訳: \(problems.sorted().joined(separator: " / "))")
    }

    @Test("画面に出す文字列は、すべて String Catalog に入っている")
    func sourceStringsAreInCatalog() throws {
        let keys = Set(try catalog().keys)
        // Text("…")・Button("…")・.help("…")・String(localized: "…")・help: "…" など、訳して表示する文字列
        // （\\( で差し込む文字列は、キーの形が変わるので対象にしない）
        let pattern = try NSRegularExpression(pattern:
            #"(?:\b(?:Text|Button|Label|Toggle|Picker|Menu|CommandMenu|TextField|help|accessibilityLabel|confirmationDialog|navigationTitle)\(|\bString\(localized: |\b(?:help|title): )"([^"\\]+)""#)
        let folder = Self.repository.appendingPathComponent("Arnuo")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        var missing: [String] = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            for match in pattern.matches(in: source, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: source) else { continue }
                let key = String(source[keyRange])
                if !keys.contains(key) { missing.append("\(file.lastPathComponent): \(key)") }
            }
        }
        #expect(missing.isEmpty, "String Catalog にない文字列: \(missing.sorted().joined(separator: " / "))")
    }

    @Test("Info.plist の対応言語が、String Catalog の言語と同じ")
    func infoPlistLanguagesMatch() throws {
        let url = Self.repository.appendingPathComponent("Support/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        let languages = try #require(plist["CFBundleLocalizations"] as? [String])
        #expect(Set(languages) == Self.languages)
    }
}
