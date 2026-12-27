import SwiftUI

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var name: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum StorageKeys {
    static let accent = "appearance.accent"
    static let theme = "appearance.theme"
    static let completedOnboarding = "onboarding.completed"
    static let lastWhatsNew = "onboarding.lastWhatsNewVersion"
}
