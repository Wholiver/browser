import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .system:
            return L10n.string("Follow System")
        case .english:
            return "English"
        case .simplifiedChinese:
            return "简体中文"
        }
    }
}

final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    private static let storageKey = "ui.app.language"
    private static let appleLanguagesKey = "AppleLanguages"

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
            applyAppleLanguagesOverride()
        }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.storageKey)
        language = saved.flatMap(AppLanguage.init(rawValue:)) ?? .system
        applyAppleLanguagesOverride()
    }

    var locale: Locale {
        switch language {
        case .system:
            return .autoupdatingCurrent
        case .english:
            return Locale(identifier: "en")
        case .simplifiedChinese:
            return Locale(identifier: "zh-Hans")
        }
    }

    private func applyAppleLanguagesOverride() {
        switch language {
        case .system:
            UserDefaults.standard.removeObject(forKey: Self.appleLanguagesKey)
        case .english, .simplifiedChinese:
            UserDefaults.standard.set([language.rawValue], forKey: Self.appleLanguagesKey)
        }
    }
}

enum L10n {
    static func string(_ key: String, locale: Locale = LocalizationManager.shared.locale) -> String {
        var resource = LocalizedStringResource(String.LocalizationValue(key), bundle: .main)
        resource.locale = locale
        return String(localized: resource)
    }

    static func format(_ key: String, locale: Locale = LocalizationManager.shared.locale, _ arguments: CVarArg...) -> String {
        let format = string(key, locale: locale)
        return String(format: format, locale: locale, arguments: arguments)
    }
}
