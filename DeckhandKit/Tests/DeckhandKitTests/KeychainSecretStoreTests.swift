import Foundation
import Testing
@testable import DeckhandKit

/// Runs against the real Keychain. `swift test` binaries aren't provisioned, like a Mac app
/// built without a provisioning profile, so the data-protection keychain refuses them (-34018).
@Suite(.serialized) struct KeychainFallbackTests {
    let store = KeychainSecretStore(service: "net.hackfoundry.Deckhand.tests.\(UUID().uuidString)", synchronizable: false)
    let key = SecretKey(account: "probe")

    @Test func roundTripsWithoutDataProtectionEntitlement() throws {
        defer { try? store.delete(key) }
        try store.set("secret", for: key)
        #expect(try store.string(for: key) == "secret")
        try store.set("changed", for: key)
        #expect(try store.string(for: key) == "changed")
        try store.delete(key)
        #expect(try store.string(for: key) == nil)
    }

    @Test func syncedWritesStillWork() throws {
        let synced = KeychainSecretStore(service: store.service, synchronizable: true)
        defer { try? synced.delete(key) }
        try synced.set("secret", for: key)
        #expect(try synced.string(for: key) == "secret")
    }

    @Test func errorsExplainTheStatus() {
        #expect(KeychainError(status: -34018).localizedDescription.contains("-34018"))
    }
}
