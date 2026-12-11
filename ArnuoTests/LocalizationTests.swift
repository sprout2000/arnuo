import Foundation
import Testing

/// Finds missing translations (strings without a translation in some language).
/// Reads the String Catalog (Localizable.xcstrings) and the source code directly from the repository
@Suite("Localization")
struct LocalizationTests {
    /// The languages the app supports (the same as CFBundleLocalizations in Info.plist)
    static let languages: Set<String> = ["ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu", "id", "it", "ja", "ko", "ms", "nb", "nl", "pl", "pt", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh-Hans", "zh-Hant"]

    /// The repository's top folder (two levels above this file)
    private static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()

    /// The String Catalog's contents (key → language → translation)
    private func catalog() throws -> [String: [String: String]] {
        let url = Self.repository.appendingPathComponent("Arnuo/Localizable.xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        var result: [String: [String: String]] = [:]
        for (key, value) in strings {
            let entry = value as? [String: Any] ?? [:]
            // Skip strings marked as not to be translated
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

    @Test("Every string has translations in all 30 languages")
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
        #expect(problems.isEmpty, "Strings without a translation: \(problems.joined(separator: " / "))")
    }

    @Test("Every translation has the same number of placeholders such as %lld and %@")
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
        #expect(problems.isEmpty, "Translations with mismatched placeholders: \(problems.sorted().joined(separator: " / "))")
    }

    @Test("Every string shown on screen is in the String Catalog")
    func sourceStringsAreInCatalog() throws {
        let keys = Set(try catalog().keys)
        // Strings translated for display, such as Text("…"), Button("…"), .help("…"), String(localized: "…") and help: "…"
        // (strings with \\( interpolation are skipped, since their keys take a different form)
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
        #expect(missing.isEmpty, "Strings missing from the String Catalog: \(missing.sorted().joined(separator: " / "))")
    }

    @Test("The languages in Info.plist match the String Catalog's languages")
    func infoPlistLanguagesMatch() throws {
        let url = Self.repository.appendingPathComponent("Support/Info.plist")
        let plist = try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), format: nil) as? [String: Any])
        let languages = try #require(plist["CFBundleLocalizations"] as? [String])
        #expect(Set(languages) == Self.languages)
    }
}
