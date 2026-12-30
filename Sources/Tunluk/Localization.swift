import Foundation

extension Notification.Name {
    static let appLanguageChanged = Notification.Name("appLanguageChanged")
}

enum AppLanguage: String, CaseIterable {
    case en, tr
    case zhHans = "zh-Hans"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .en
    }

    static func select(_ value: String) {
        guard let language = Self(rawValue: value), current != language else { return }
        UserDefaults.standard.set(value, forKey: "appLanguage")
        NotificationCenter.default.post(name: .appLanguageChanged, object: nil)
    }
}

func L(_ en: String, _ tr: String, _ zh: String? = nil) -> String {
    switch AppLanguage.current {
    case .en: return en
    case .tr: return tr
    case .zhHans: return zh ?? simplifiedChinese[en] ?? en
    }
}

extension ShortcutFailure {
    var message: String {
        switch self {
        case .handler:
            return L("Tunluk couldn’t start listening for shortcuts.",
                     "Tunluk kısayolları dinlemeye başlayamadı.", "Tunluk 无法开始监听快捷键。")
        case .forward:
            return L("The forward shortcut may be in use. Shift-Tab still works with the selected modifiers.",
                     "İleri geçiş kısayolu kullanımda olabilir. Seçili tuşlarla Shift-Tab çalışıyor.",
                     "向前切换快捷键可能已被占用。仍可按住所选修饰键并按 Shift-Tab 向后切换。")
        case .backward:
            return L("The reverse shortcut (Shift-Tab) may be in use. Forward switching is available.",
                     "Geri geçiş kısayolu (Shift-Tab) kullanımda olabilir. İleri geçiş kullanılabilir.",
                     "向后切换快捷键（Shift-Tab）可能已被占用。仍可向前切换。")
        case .both:
            return L("Neither direction is available. Another app or macOS may be using this shortcut.",
                     "İki yönde de geçiş yapılamıyor. Bu kısayolu başka bir uygulama veya macOS kullanıyor olabilir.",
                     "两个方向均不可用。其他 App 或 macOS 可能正在使用此快捷键。")
        }
    }
}
