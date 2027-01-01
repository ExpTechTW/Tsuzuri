// Interface strings in 繁體中文, 日本語 and English: Resources/<language>.lproj/Localizable.strings, copied into the
// input method and the settings app by build.sh. Shared by the input method (input menu, the candidate window's
// tag), the settings app and the harness. The language follows the system unless the settings choose one; a key
// missing from a language falls back to English, then to the key itself.

import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"
    case english = "en"

    var id: Self { self }

    static let available: [AppLanguage] = [.traditionalChinese, .japanese, .english]

    /// The language the system's preferences pick among ours; English when none of them is preferred.
    static var systemChoice: AppLanguage {
        let preferences = Locale.preferredLanguages
        guard let match = Bundle.preferredLocalizations(from: available.map(\.rawValue), forPreferences: preferences).first,
              let language = AppLanguage(rawValue: match) else { return .english }
        // the lookup falls back to its first candidate when nothing matches; only accept a real match
        let code = match.prefix { $0 != "-" }
        return preferences.contains { $0.prefix { $0 != "-" } == code } ? language : .english
    }

    var resolved: AppLanguage { self == .system ? Self.systemChoice : self }

    /// Each language is named in itself, so it can be found from any other.
    var displayName: String {
        switch self {
        case .system: LF("language.system", Self.systemChoice.displayName)
        case .traditionalChinese: "繁體中文"
        case .japanese: "日本語"
        case .english: "English"
        }
    }

    var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }
}

enum Strings {
    /// Where the .lproj folders are: the running bundle; the harness points it at platform/macos/Resources.
    static var bundle = Bundle.main {
        didSet { current = nil }
    }
    private static var table: [String: String] = [:]
    private static var fallback: [String: String] = [:]
    private static var current: AppLanguage?

    /// Uses `language` for every string from now on.
    static func use(_ language: AppLanguage) {
        let resolved = language.resolved
        fallback = load(.english)
        table = resolved == .english ? fallback : load(resolved)
        current = language
    }

    private static func load(_ language: AppLanguage) -> [String: String] {
        guard let url = bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language.rawValue),
              let strings = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return strings
    }

    static func string(_ key: String) -> String {
        if current == nil { use(TsuzuriSettings.load().language) }
        return table[key] ?? fallback[key] ?? key
    }
}

func L(_ key: String) -> String {
    Strings.string(key)
}

func LF(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), locale: Locale.current, arguments: arguments)
}
