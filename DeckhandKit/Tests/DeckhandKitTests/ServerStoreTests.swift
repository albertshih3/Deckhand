import Foundation
import SwiftData
import Testing
@testable import DeckhandKit

@MainActor
@Suite struct ServerStoreTests {
    let secrets = InMemorySecretStore()
    let store: ServerStore

    init() throws {
        store = ServerStore(container: try DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true), secrets: secrets)
    }

    func sample(name: String = "Home") -> ServerConfig {
        ServerConfig(name: name, endpoints: [
            EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!, wifiNames: ["HomeNet", "HomeNet-5G"]),
            EndpointConfig(kind: .remote, url: URL(string: "https://dockge.example.com")!, headerPreset: .cloudflareAccess),
        ])
    }

    @Test func roundTripsConfig() throws {
        let config = sample()
        try store.save(config)
        #expect(try store.servers() == [config])
        #expect(try store.server(id: config.id) == config)
    }

    @Test func updatesEndpointsAndRemovesOrphans() throws {
        var config = sample()
        try store.save(config)
        config.endpoints.removeFirst()
        config.endpoints.append(EndpointConfig(kind: .local, url: URL(string: "http://10.0.0.2:5001")!))
        config.selectionMode = .remote
        try store.save(config)
        #expect(try store.server(id: config.id) == config)
        #expect(try store.context.fetch(FetchDescriptor<EndpointRecord>()).count == 2)
    }

    @Test func savesHeaderValuesAsSecrets() throws {
        let config = sample()
        let remote = config.endpoints[1]
        try store.save(config, headerValues: [remote.id: ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"]])
        #expect(try remote.headers(from: secrets) == ["CF-Access-Client-Id": "id", "CF-Access-Client-Secret": "secret"])
    }

    @Test func deleteRemovesRecordsAndSecrets() throws {
        let config = sample()
        try store.save(config, headerValues: [config.endpoints[1].id: ["CF-Access-Client-Id": "id"]])
        try secrets.set("jwt", for: .dockgeToken(server: config.id))
        try store.delete(id: config.id)
        #expect(try store.servers().isEmpty)
        #expect(try store.context.fetch(FetchDescriptor<EndpointRecord>()).isEmpty)
        #expect(secrets.count == 0)
    }

    @Test func ordersAndDeduplicates() throws {
        let a = sample(name: "A"), b = sample(name: "B")
        try store.save(a)
        try store.save(b)
        try store.reorder([b.id, a.id])
        #expect(try store.servers().map(\.name) == ["B", "A"])

        // CloudKit can deliver a duplicate record for the same server.
        let duplicate = ServerRecord(id: a.id, name: "A (dup)")
        duplicate.sortOrder = 5
        store.context.insert(duplicate)
        try store.context.save()
        #expect(try store.servers().map(\.name) == ["B", "A"])
    }
}

@Suite struct PreferencesTests {
    @Test func iCloudSyncDefaultsOn() {
        let suite = "deckhand.tests.\(UUID().uuidString)"
        let preferences = DeckhandPreferences(suiteName: suite)
        #expect(preferences.iCloudSync)
        preferences.iCloudSync = false
        #expect(!DeckhandPreferences(suiteName: suite).iCloudSync)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@Suite struct SnapshotStoreTests {
    @Test func fileStoreRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "deckhand-snapshots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSnapshotStore(directory: directory)
        let server = UUID()
        #expect(store.load(server: server) == nil)

        let snapshot = StackSnapshot(savedAt: Date(timeIntervalSince1970: 1_800_000_000), stacksByAgent: [
            "": [StackSummary(name: "immich", status: .running)],
        ])
        store.save(snapshot, server: server)
        #expect(store.load(server: server) == snapshot)
        store.delete(server: server)
        #expect(store.load(server: server) == nil)
    }
}

/// Runs only where the test process may use the data-protection keychain (signed hosts).
@Suite(.enabled(if: KeychainProbe.usable, "Keychain unavailable to this test process (unsigned)"))
struct KeychainSecretStoreTests {
    @Test func storesReadsAndDeletes() throws {
        let store = KeychainSecretStore(service: "net.hackfoundry.Deckhand.tests", synchronizable: false)
        let key = SecretKey(account: "test.\(UUID().uuidString)")
        try store.set("value", for: key)
        #expect(try store.string(for: key) == "value")
        try store.set("value2", for: key)
        #expect(try store.string(for: key) == "value2")
        try store.delete(key)
        #expect(try store.string(for: key) == nil)
    }
}

enum KeychainProbe {
    static let usable: Bool = {
        let store = KeychainSecretStore(service: "net.hackfoundry.Deckhand.tests", synchronizable: false)
        let key = SecretKey(account: "probe")
        do {
            try store.set("x", for: key)
            try store.delete(key)
            return true
        } catch {
            return false
        }
    }()
}
