import SwiftUI

/// The app tint. Teal is Deckhand's own; the rest are system colors, which adapt to dark mode.
enum AccentChoice: String, CaseIterable, Identifiable {
    case teal, blue, indigo, purple, pink, red, orange, green, graphite

    var id: Self { self }

    var name: String {
        switch self {
        case .teal: String(localized: "Deckhand Teal")
        case .blue: String(localized: "Blue")
        case .indigo: String(localized: "Indigo")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .green: String(localized: "Green")
        case .graphite: String(localized: "Graphite")
        }
    }

    var color: Color {
        switch self {
        case .teal: .deckhandTeal
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .graphite: .gray
        }
    }
}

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

extension Color {
    /// Deep sea teal in light mode, a brighter teal in dark mode.
    static let deckhandTeal = Color(light: (0.051, 0.478, 0.518), dark: (0.290, 0.773, 0.804))

    init(light: (Double, Double, Double), dark: (Double, Double, Double)) {
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }
}
