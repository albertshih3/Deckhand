import SwiftUI

/// The app tint. Teal is Deckhand's own; the rest are system colors, which adapt to dark mode.
public enum AccentChoice: String, CaseIterable, Identifiable, Sendable {
    case teal, blue, indigo, purple, pink, red, orange, green, graphite

    public var id: Self { self }

    public var name: String {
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

    public var color: Color {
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

public extension Color {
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
