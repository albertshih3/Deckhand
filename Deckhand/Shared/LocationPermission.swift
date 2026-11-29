import CoreLocation
import DeckhandKit

/// Reads the current Wi-Fi name, asking for location permission first (iOS requires it).
@MainActor
final class WiFiNetworkReader: NSObject, CLLocationManagerDelegate {
    enum Failure: Error {
        case permissionDenied
        case preciseLocationOff
        case notOnWiFi

        var message: String {
            switch self {
            case .permissionDenied: String(localized: "Allow location access for Deckhand in Settings to read your Wi-Fi network's name.")
            case .preciseLocationOff: String(localized: "Turn on Precise Location for Deckhand in Settings to read your Wi-Fi network's name.")
            case .notOnWiFi: String(localized: "Connect to your home Wi-Fi network, then try again.")
            }
        }
    }

    private let manager = CLLocationManager()
    private var waiter: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
    }

    func currentNetworkName() async -> Result<String, Failure> {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                waiter = continuation
                manager.requestWhenInUseAuthorization()
            }
        }
        switch manager.authorizationStatus {
        case .denied, .restricted, .notDetermined:
            return .failure(.permissionDenied)
        default:
            break
        }
        if manager.accuracyAuthorization == .reducedAccuracy { return .failure(.preciseLocationOff) }
        guard let name = await SystemWiFiNameProvider().currentWiFiName() else { return .failure(.notOnWiFi) }
        return .success(name)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard manager.authorizationStatus != .notDetermined else { return }
            self.waiter?.resume()
            self.waiter = nil
        }
    }
}
