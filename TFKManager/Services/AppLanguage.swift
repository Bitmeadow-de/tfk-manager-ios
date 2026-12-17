import Foundation
import ObjectiveC

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case german = "de"
    case english = "en"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: L10n.s("Systemsprache")
        case .german: "Deutsch"
        case .english: "English"
        }
    }

    var locale: Locale {
        switch self {
        case .system: Locale.autoupdatingCurrent
        case .german: Locale(identifier: "de")
        case .english: Locale(identifier: "en")
        }
    }

    fileprivate var code: String? {
        switch self {
        case .system: nil
        case .german: "de"
        case .english: "en"
        }
    }
}

enum LanguageStore {
    private static let key = "app.language"

    static var stored: AppLanguage {
        get { AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// In-app language override without restarting. `Bundle.localizedString` is swizzled so SwiftUI
/// `Text` and Foundation string lookups resolve against the selected `.lproj` bundle; `L10n.s`
/// handles the explicit `String(localized:)` lookups in app code.
enum LanguageBundle {
    nonisolated(unsafe) static var current: Bundle?
    nonisolated(unsafe) private static var swizzled = false

    static func installSwizzle() {
        guard !swizzled else { return }
        swizzled = true
        let original = #selector(Bundle.localizedString(forKey:value:table:))
        let replacement = #selector(Bundle.tfk_localizedString(forKey:value:table:))
        guard let originalMethod = class_getInstanceMethod(Bundle.self, original),
              let replacementMethod = class_getInstanceMethod(Bundle.self, replacement) else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    static func apply(_ language: AppLanguage) {
        installSwizzle()
        if let code = language.code,
           let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            current = bundle
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        } else {
            current = nil
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
    }
}

extension Bundle {
    @objc func tfk_localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if self == Bundle.main, let bundle = LanguageBundle.current {
            return bundle.localizedString(forKey: key, value: value, table: tableName)
        }
        return self.tfk_localizedString(forKey: key, value: value, table: tableName)
    }
}

enum L10n {
    static func s(_ key: String) -> String {
        if let bundle = LanguageBundle.current {
            return bundle.localizedString(forKey: key, value: key, table: nil)
        }
        return Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }
}
