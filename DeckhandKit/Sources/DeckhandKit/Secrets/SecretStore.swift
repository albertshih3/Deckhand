import Foundation
import Security

/// Identifies a secret.
public struct SecretKey: Sendable, Hashable {
    public var account: String

    public init(account: String) { self.account = account }

    /// The Dockge session token for a server.
    public static func dockgeToken(server: UUID) -> SecretKey { SecretKey(account: "dockge-token.\(server.uuidString)") }
    /// A header value for an endpoint (e.g. a Cloudflare Access client secret).
    public static func header(endpoint: UUID, name: String) -> SecretKey { SecretKey(account: "header.\(endpoint.uuidString).\(name)") }

    /// Every key belonging to a server and its endpoints (for cleanup on delete).
    public static func all(for server: ServerConfig) -> [SecretKey] {
        [dockgeToken(server: server.id)] + server.endpoints.flatMap { endpoint in
            (endpoint.headerNames + EndpointConfig.cloudflareHeaderNames + endpoint.customHeaderNames)
                .map { header(endpoint: endpoint.id, name: $0) }
        }
    }
}

/// Where credentials live. Never SwiftData: secrets stay out of the CloudKit record store.
public protocol SecretStore: Sendable {
    func string(for key: SecretKey) throws -> String?
    func set(_ value: String?, for key: SecretKey) throws
}

extension SecretStore {
    public func delete(_ key: SecretKey) throws { try set(nil, for: key) }
}

/// For tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretKey: String]

    public init(_ values: [SecretKey: String] = [:]) { self.values = values }

    public func string(for key: SecretKey) throws -> String? {
        lock.withLock { values[key] }
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        lock.withLock { values[key] = value }
    }

    public var count: Int { lock.withLock { values.count } }
}

public struct KeychainError: Error, Hashable, CustomStringConvertible {
    public var status: OSStatus
    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
        return "Keychain error \(status): \(message)"
    }
}

/// Generic-password items in the data-protection keychain.
///
/// `synchronizable` controls whether new writes go to iCloud Keychain. Reads and deletes
/// match either kind, so flipping the setting doesn't orphan items; call
/// `resave(_:synchronizable:)` to move existing items across.
public struct KeychainSecretStore: SecretStore {
    public var service: String
    public var synchronizable: Bool
    public var accessGroup: String?
    /// When set, decides `synchronizable` at each write (so a settings toggle applies at once).
    public var synchronizableProvider: (@Sendable () -> Bool)?

    public init(service: String = "net.hackfoundry.Deckhand", synchronizable: Bool, accessGroup: String? = nil,
                synchronizableProvider: (@Sendable () -> Bool)? = nil) {
        self.service = service
        self.synchronizable = synchronizable
        self.accessGroup = accessGroup
        self.synchronizableProvider = synchronizableProvider
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func string(for key: SecretKey) throws -> String? {
        var query = baseQuery(key)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return String(decoding: data, as: UTF8.self)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        var deleteQuery = baseQuery(key)
        deleteQuery[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        let deleted = SecItemDelete(deleteQuery as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw KeychainError(status: deleted) }
        guard let value else { return }

        let synchronizable = synchronizableProvider?() ?? synchronizable
        var addQuery = baseQuery(key)
        addQuery[kSecValueData as String] = Data(value.utf8)
        addQuery[kSecAttrSynchronizable as String] = synchronizable
        // Synced items must be usable on other devices; local-only items stay on this one.
        addQuery[kSecAttrAccessible as String] = synchronizable ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Rewrites `keys` with a new sync setting (when the user toggles iCloud sync).
    public static func resave(_ keys: [SecretKey], service: String = "net.hackfoundry.Deckhand", synchronizable: Bool) throws {
        let store = KeychainSecretStore(service: service, synchronizable: synchronizable)
        for key in keys {
            if let value = try store.string(for: key) { try store.set(value, for: key) }
        }
    }
}
