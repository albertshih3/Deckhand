import Foundation
import Testing
@testable import DeckhandKit

/// Records which endpoints were probed and answers from a fixed set.
final class ProbeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var probed: [URL] = []
    let reachable: Set<URL>

    init(reachable: Set<URL> = []) { self.reachable = reachable }

    var calls: [URL] { lock.withLock { probed } }

    var resolver: EndpointResolver {
        EndpointResolver { endpoint in
            self.lock.withLock { self.probed.append(endpoint.url) }
            return self.reachable.contains(endpoint.url)
        }
    }
}

@Suite struct EndpointResolverTests {
    let lan = URL(string: "http://192.168.1.10:5001")!
    let lan2 = URL(string: "http://10.0.0.5:5001")!
    let wan = URL(string: "https://dockge.example.com")!

    func server(rules: [String] = ["HomeNet"], mode: EndpointSelectionMode = .automatic) -> ServerConfig {
        ServerConfig(name: "Home", endpoints: [
            EndpointConfig(kind: .local, url: lan, wifiNames: rules),
            EndpointConfig(kind: .remote, url: wan, headerPreset: .cloudflareAccess),
        ], selectionMode: mode)
    }

    @Test func manualOverrides() async throws {
        let probe = ProbeRecorder()
        let local = try await probe.resolver.resolve(server(mode: .local), context: NetworkContext())
        #expect(local.endpoint.url == lan)
        #expect(local.reason == .manualOverride)
        let remote = try await probe.resolver.resolve(server(mode: .remote), context: NetworkContext(isOnWiFi: true, wifiName: "HomeNet"))
        #expect(remote.endpoint.url == wan)
        #expect(probe.calls.isEmpty)
    }

    @Test func manualOverrideWithoutThatKindThrows() async {
        let onlyRemote = ServerConfig(name: "x", endpoints: [EndpointConfig(kind: .remote, url: wan)], selectionMode: .local)
        await #expect(throws: EndpointResolverError.noEndpoint(.local)) {
            try await ProbeRecorder().resolver.resolve(onlyRemote, context: NetworkContext())
        }
    }

    @Test func noEndpointsThrows() async {
        await #expect(throws: EndpointResolverError.noEndpoints) {
            try await ProbeRecorder().resolver.resolve(ServerConfig(name: "x", endpoints: []), context: NetworkContext())
        }
    }

    @Test func singleEndpointNeedsNoProbe() async throws {
        let probe = ProbeRecorder()
        let only = ServerConfig(name: "x", endpoints: [EndpointConfig(kind: .remote, url: wan)])
        let result = try await probe.resolver.resolve(only, context: NetworkContext())
        #expect(result == EndpointResolution(endpoint: only.endpoints[0], reason: .onlyEndpoint))
        #expect(probe.calls.isEmpty)
    }

    @Test func wifiRuleMatchUsesLocalWithoutProbing() async throws {
        let probe = ProbeRecorder()
        let result = try await probe.resolver.resolve(server(), context: NetworkContext(isOnWiFi: true, wifiName: "HomeNet"))
        #expect(result.endpoint.url == lan)
        #expect(result.reason == .wifiRuleMatched("HomeNet"))
        #expect(probe.calls.isEmpty)
    }

    @Test func otherWifiUsesRemoteWithoutProbing() async throws {
        let probe = ProbeRecorder(reachable: [lan])
        let result = try await probe.resolver.resolve(server(), context: NetworkContext(isOnWiFi: true, wifiName: "CoffeeShop"))
        #expect(result.endpoint.url == wan)
        #expect(result.reason == .wifiRuleNotMatched("CoffeeShop"))
        #expect(probe.calls.isEmpty)
    }

    @Test func cellularWithRulesUsesRemote() async throws {
        let probe = ProbeRecorder(reachable: [lan])
        let result = try await probe.resolver.resolve(server(), context: NetworkContext(isOnWiFi: false, wifiName: nil))
        #expect(result.endpoint.url == wan)
        #expect(result.reason == .wifiRuleNotMatched(nil))
        #expect(probe.calls.isEmpty)
    }

    @Test func unknownWifiNameFallsBackToProbe() async throws {
        // On Wi-Fi but location permission denied: the name is unknown.
        let reachable = ProbeRecorder(reachable: [lan])
        let local = try await reachable.resolver.resolve(server(), context: NetworkContext(isOnWiFi: true, wifiName: nil))
        #expect(local.endpoint.url == lan)
        #expect(local.reason == .localReachable)

        let unreachable = ProbeRecorder()
        let remote = try await unreachable.resolver.resolve(server(), context: NetworkContext(isOnWiFi: true, wifiName: nil))
        #expect(remote.endpoint.url == wan)
        #expect(remote.reason == .localUnreachable)
        #expect(unreachable.calls == [lan])
    }

    @Test func noRulesProbesEvenOnCellular() async throws {
        // e.g. Tailscale subnet routing makes the LAN IP reachable away from home.
        let probe = ProbeRecorder(reachable: [lan])
        let result = try await probe.resolver.resolve(server(rules: []), context: NetworkContext(isOnWiFi: false))
        #expect(result.endpoint.url == lan)
        #expect(result.reason == .localReachable)
    }

    @Test func probesLocalsInOrder() async throws {
        let config = ServerConfig(name: "x", endpoints: [
            EndpointConfig(kind: .local, url: lan),
            EndpointConfig(kind: .local, url: lan2),
            EndpointConfig(kind: .remote, url: wan),
        ])
        let probe = ProbeRecorder(reachable: [lan2])
        let result = try await probe.resolver.resolve(config, context: NetworkContext(isOnWiFi: true))
        #expect(result.endpoint.url == lan2)
        #expect(probe.calls == [lan, lan2])
    }

    @Test func onlyLocalsFallBackToFirst() async throws {
        let config = ServerConfig(name: "x", endpoints: [EndpointConfig(kind: .local, url: lan), EndpointConfig(kind: .local, url: lan2)])
        let result = try await ProbeRecorder().resolver.resolve(config, context: NetworkContext())
        #expect(result.endpoint.url == lan)
        #expect(result.reason == .localUnreachable)
    }

    @Test func wifiMatchIsExact() async throws {
        let result = try await ProbeRecorder().resolver.resolve(server(), context: NetworkContext(isOnWiFi: true, wifiName: "homenet"))
        #expect(result.endpoint.url == wan)
    }
}
