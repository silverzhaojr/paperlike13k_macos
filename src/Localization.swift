import Foundation

/// The language the app shows. `system` follows macOS: the first of the user's languages that the app
/// has strings for, otherwise English.
enum AppLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    static let defaultsKey = "PaperlikeControl.Language"

    /// The saved choice. Read by `L()` on any thread, so it reads UserDefaults directly.
    static var stored: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    /// The `.lproj` name to use, e.g. "zh-Hans". "en" is the source language: its strings are the keys.
    /// `system` asks Foundation to match the user's languages (such as "zh-Hans-CN" or "zh-Hant-TW")
    /// against the languages in Info.plist (CFBundleLocalizations), falling back to English.
    var resolvedCode: String {
        switch self {
        case .simplifiedChinese, .english: return rawValue
        case .system:
            let available = Bundle.main.localizations
            let matched = Bundle.preferredLocalizations(from: available, forPreferences: Locale.preferredLanguages)
            return matched.first ?? "en"
        }
    }
}

/// Holds the language choice for the views. They observe it, so they redraw when it changes.
final class LanguageState: ObservableObject {
    static let shared = LanguageState()

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.defaultsKey)
            NotificationCenter.default.post(name: .appLanguageDidChange, object: nil)
        }
    }

    private init() {
        language = AppLanguage.stored
    }
}

extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("PaperlikeControl.appLanguageDidChange")
}

/// Translates a string. `key` is the English source text, and the key in
/// `src/Resources/zh-Hans.lproj/Localizable.strings`. Keys must be string literals, so that the
/// translations can be found in the code. To add a language, add a `<code>.lproj` folder with a
/// Localizable.strings file, and the code in Info.plist (CFBundleLocalizations).
func L(_ key: String) -> String {
    let code = AppLanguage.stored.resolvedCode
    guard code != "en",
          let path = Bundle.main.path(forResource: code, ofType: "lproj"),
          let bundle = Bundle(path: path)
    else {
        return key
    }
    return bundle.localizedString(forKey: key, value: key, table: nil)
}
