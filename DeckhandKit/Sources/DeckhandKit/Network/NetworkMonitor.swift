import Foundation
import Network
import os

/// Watches the network path. `changes` yields when connectivity or the interface type
/// changes (e.g. Wi-Fi ↔ cellular), which is when endpoints should be re-resolved.
public final class NetworkMonitor: Sendable {
    private struct State {
        var isConnected = true
        var isOnWiFi = false
        var hasPath = false
    }

    private let monitor = NWPathMonitor()
    private let state = OSAllocatedUnfairLock(initialState: State())
    public let changes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    public init() {
        (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let state = self.state
        let continuation = self.continuation
        monitor.pathUpdateHandler = { path in
            let connected = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            let changed = state.withLock { state in
                defer { state = State(isConnected: connected, isOnWiFi: wifi, hasPath: true) }
                return state.hasPath && (state.isConnected != connected || state.isOnWiFi != wifi)
            }
            if changed { continuation.yield() }
        }
        monitor.start(queue: DispatchQueue(label: "net.hackfoundry.Deckhand.network"))
    }

    deinit {
        monitor.cancel()
        continuation.finish()
    }

    public var isConnected: Bool { state.withLock { $0.isConnected } }
    public var isOnWiFi: Bool { state.withLock { $0.isOnWiFi } }

    /// The current context, including the Wi-Fi name when the provider can read it.
    public func context(wifi: any WiFiNameProvider) async -> NetworkContext {
        let onWiFi = isOnWiFi
        return NetworkContext(isConnected: isConnected, isOnWiFi: onWiFi, wifiName: onWiFi ? await wifi.currentWiFiName() : nil)
    }
}
