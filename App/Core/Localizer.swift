import Foundation
import TrackerDomain

/// Text in the language chosen in Settings. Switching works at once, without a relaunch, and covers
/// notifications and exported reports as well as screens.
enum Localizer {
    private(set) static var language: AppLanguage = .ukrainian
    private static var bundle = catalog(for: .ukrainian)

    static func use(_ newLanguage: AppLanguage) {
        guard newLanguage != language else { return }
        language = newLanguage
        bundle = catalog(for: newLanguage)
    }

    /// Both locales use a 24-hour clock and metric habits.
    static var locale: Locale { Locale(identifier: language == .ukrainian ? "uk_UA" : "en_GB") }

    static func text(_ key: String, _ arguments: [any CVarArg]) -> String {
        let prefix = key.prefix { $0 != "." }
        let table = prefix.prefix(1).uppercased() + prefix.dropFirst()
        let format = bundle.localizedString(forKey: key, value: "⟦\(key)⟧", table: table)
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }

    private static func catalog(for language: AppLanguage) -> Bundle {
        Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    }
}

/// Localised text. The part of the key before the first dot names the string catalog.
func tr(_ key: String, _ arguments: any CVarArg...) -> String { Localizer.text(key, arguments) }
