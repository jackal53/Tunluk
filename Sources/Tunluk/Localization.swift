import Foundation

extension Notification.Name {
    static let appLanguageChanged = Notification.Name("appLanguageChanged")
}

enum AppLanguage: String, CaseIterable {
    case en, tr

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .en
    }

    static func select(_ value: String) {
        guard let language = Self(rawValue: value), current != language else { return }
        UserDefaults.standard.set(value, forKey: "appLanguage")
        NotificationCenter.default.post(name: .appLanguageChanged, object: nil)
    }
}

func L(_ en: String, _ tr: String) -> String {
    AppLanguage.current == .tr ? tr : en
}
