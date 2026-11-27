import Foundation

/// CarWithin writes its log lines and errors with Chinese keys. Smart Auto shows them in English,
/// from `CarWithinStrings.json` (Chinese key → English text, taken from CarWithin's
/// Localizable.xcstrings), so the app gains no new .lproj localizations; a key missing from the
/// table shows as written.
enum CarWithinLanguage {
    static let argumentPattern = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)

    static let english: [String: String] = {
        guard let url = Bundle.main.url(forResource: "CarWithinStrings", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return table
    }()
}

/// Expand numbered arguments in one pass so user content containing {1} stays intact.
func CWL(_ key: String, _ arguments: [String] = []) -> String {
    let format = CarWithinLanguage.english[key] ?? key
    guard !arguments.isEmpty else { return format }
    let expression = CarWithinLanguage.argumentPattern
    var result = format
    for match in expression.matches(in: format, range: NSRange(format.startIndex..., in: format)).reversed() {
        guard let range = Range(match.range(at: 1), in: format),
              let index = Int(format[range]), arguments.indices.contains(index - 1),
              let whole = Range(match.range, in: result) else { continue }
        result.replaceSubrange(whole, with: arguments[index - 1])
    }
    return result
}
