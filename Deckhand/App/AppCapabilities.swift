import Foundation

/// Features that need paid-account capabilities (iCloud/CloudKit, Push, Access Wi-Fi
/// Information). Builds default to `DECKHAND_CAPABILITIES = NO` so any team, including a
/// free Personal Team, can run the app. Set it to `YES` once the App ID has the capabilities.
enum AppCapabilities {
    static let enabled = Bundle.main.object(forInfoDictionaryKey: "DeckhandCapabilitiesEnabled") as? String == "YES"

    /// SwiftData CloudKit sync and iCloud Keychain for server configs.
    static var iCloudSync: Bool { enabled }

    /// Reading the Wi-Fi name for "use home address on these networks".
    static var wifiRules: Bool {
        #if os(iOS)
        enabled
        #else
        true // macOS reads the SSID with location permission only.
        #endif
    }
}
