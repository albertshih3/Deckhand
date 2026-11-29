import Foundation
#if os(iOS)
import NetworkExtension
#elseif os(macOS)
import CoreWLAN
#endif

/// Reads the current Wi-Fi network name (SSID).
///
/// iOS needs the *Access Wi-Fi Information* entitlement **and** location permission
/// (precise, while in use); macOS needs location permission. Without them this returns
/// `nil`, and endpoint selection falls back to probing.
public protocol WiFiNameProvider: Sendable {
    func currentWiFiName() async -> String?
}

public struct SystemWiFiNameProvider: WiFiNameProvider {
    public init() {}

    public func currentWiFiName() async -> String? {
        #if os(iOS)
        return await NEHotspotNetwork.fetchCurrent()?.ssid
        #elseif os(macOS)
        return CWWiFiClient.shared().interface()?.ssid()
        #else
        return nil
        #endif
    }
}

/// A fixed answer, for tests and previews.
public struct StaticWiFiNameProvider: WiFiNameProvider {
    public var name: String?
    public init(_ name: String?) { self.name = name }
    public func currentWiFiName() async -> String? { name }
}
