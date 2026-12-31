import SwiftUI

/// Light or dark, chosen for this phone. Kept outside the diary, because it must be known before the diary opens.
enum Appearance: String, CaseIterable {
    case system, light, dark

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Choices that the Share extension follows too. Nothing personal goes here.
enum SharedChoices {
    private static let defaults = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)
        .flatMap(UserDefaults.init(suiteName:)) ?? .standard

    static var appearance: Appearance {
        get { defaults.string(forKey: "appearance").flatMap(Appearance.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "appearance") }
    }

    static var language: String? {
        get { defaults.string(forKey: "language") }
        set { defaults.set(newValue, forKey: "language") }
    }
}
