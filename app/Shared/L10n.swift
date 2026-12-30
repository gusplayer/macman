import Foundation

// Macman in Spanish and English. The Spanish text in the code is the key; the English one is in
// app/Resources/en.lproj/Localizable.strings. SwiftUI looks up its own literals (Text("…"), Button("…"));
// every other text goes through L("…"). tests/run.sh fails if a text has no translation.
//
// The language is the system's unless the user picks one, here or in System Settings → General →
// Language & Region → Applications: both write the same key, AppleLanguages, in the app's preferences.

/// "Hace \(n) días" → key "Hace %@ días", arguments [n]. Values look the same in both languages.
struct LText: ExpressibleByStringInterpolation {
    let key: String
    let args: [String]

    init(stringLiteral s: String) { key = s; args = [] }
    init(stringInterpolation i: Interpolation) { key = i.key; args = i.args }

    struct Interpolation: StringInterpolationProtocol {
        var key = "", args: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ s: String) { key += s }
        mutating func appendInterpolation<T>(_ v: T) { key += "%@"; args.append(String(describing: v)) }
    }
}

func L(_ t: LText) -> String { L10n.fill(L10n.text(t.key), t.args) }

enum L10n {
    static let languages = ["es", "en"]

    /// What the app is showing now; it changes when Macman is reopened. Without the translations (tests), the code's own.
    static let language = Bundle.main.path(forResource: "es", ofType: "lproj") == nil ? "es" : match(Bundle.main.preferredLocalizations)
    static var isEnglish: Bool { language == "en" }
    /// For dates and numbers written by hand.
    static let locale = Locale(identifier: isEnglish ? "en_US" : "es")

    /// A text whose key is only known at run time (a section's name, a category of the engine).
    static func text(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }

    /// %@ takes the next argument; %1$@, %2$@… a given one, for when English changes the order.
    static func fill(_ text: String, _ args: [String]) -> String {
        guard !args.isEmpty else { return text }
        var out = "", next = 0, rest = Substring(text)
        while let r = rest.range(of: "%(?:([0-9])\\$)?@", options: .regularExpression) {
            out += rest[..<r.lowerBound]
            var i = next
            if let n = rest[r].dropFirst().first?.wholeNumberValue { i = n - 1 } else { next += 1 }
            if args.indices.contains(i) { out += args[i] }
            rest = rest[r.upperBound...]
        }
        return out + rest
    }

    // MARK: the user's choice

    /// The first language of the list that Macman speaks; English for everyone else, as macOS does with the bundle.
    static func match(_ preferred: [String]) -> String {
        preferred.lazy.compactMap { p in languages.first { p == $0 || p.hasPrefix($0 + "-") || p.hasPrefix($0 + "_") } }.first ?? "en"
    }

    /// "es" or "en" when the user picked one, nil when it follows the system.
    static var choice: String? {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let own = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String], !own.isEmpty else { return nil }
            return match(own)
        }
        set {
            if let newValue { UserDefaults.standard.set([newValue], forKey: "AppleLanguages") } else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        }
    }

    /// What it will show after reopening.
    static var pending: String {
        choice ?? match(CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? [])
    }
}
