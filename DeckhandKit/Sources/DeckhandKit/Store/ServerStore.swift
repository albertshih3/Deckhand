import Foundation
import SwiftData

public enum DeckhandStorage {
    public static let cloudKitContainerIdentifier = "iCloud.net.hackfoundry.Deckhand"
    public static let schema = Schema([ServerRecord.self, EndpointRecord.self])

    /// The app's model container. Changing `iCloudSync` takes effect on next launch.
    public static func makeContainer(iCloudSync: Bool, inMemory: Bool = false) throws -> ModelContainer {
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: inMemory,
            cloudKitDatabase: iCloudSync && !inMemory ? .private(cloudKitContainerIdentifier) : .none
        )
        return try ModelContainer(for: schema, configurations: configuration)
    }
}

/// CRUD for servers. Configs go to SwiftData; header values and tokens to the `SecretStore`.
@MainActor
public final class ServerStore {
    /// Retained: a `ModelContext` doesn't keep its container alive.
    public let container: ModelContainer
    public let context: ModelContext
    public let secrets: any SecretStore

    public init(container: ModelContainer, secrets: any SecretStore) {
        self.container = container
        self.context = container.mainContext
        self.secrets = secrets
    }

    /// All servers, de-duplicated by id (CloudKit may deliver duplicates), in display order.
    public func servers() throws -> [ServerConfig] {
        let records = try context.fetch(FetchDescriptor<ServerRecord>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]))
        var seen = Set<UUID>()
        return records.compactMap { record in
            guard seen.insert(record.id).inserted else { return nil }
            return record.config
        }
    }

    public func server(id: UUID) throws -> ServerConfig? {
        try record(id: id)?.config
    }

    /// Inserts or updates a server. `headerValues` (endpoint id → header name → value) are saved
    /// as secrets; pass `nil` for a value to remove it.
    public func save(_ config: ServerConfig, headerValues: [UUID: [String: String?]] = [:]) throws {
        let existing = try record(id: config.id)
        let staleKeys = existing?.config.map { Self.headerKeys(SecretKey.all(for: $0)) } ?? []
        let record = existing ?? {
            let record = ServerRecord(id: config.id)
            context.insert(record)
            return record
        }()
        record.apply(config, in: context)
        try context.save()

        // Header values of removed endpoints, or of headers an endpoint no longer sends.
        let inUse = Set(config.endpoints.flatMap { endpoint in endpoint.headerNames.map { SecretKey.header(endpoint: endpoint.id, name: $0) } })
        // Best effort: a Keychain hiccup here mustn't stop the server from saving.
        for key in staleKeys where !inUse.contains(key) { try? secrets.delete(key) }

        for (endpointID, values) in headerValues {
            for (name, value) in values {
                try secrets.set(value, for: .header(endpoint: endpointID, name: name))
            }
        }
    }

    /// Deletes a server, its endpoints and every secret belonging to them.
    public func delete(id: UUID) throws {
        let records = try context.fetch(FetchDescriptor<ServerRecord>(predicate: #Predicate { $0.id == id }))
        for record in records {
            if let config = record.config {
                for key in SecretKey.all(for: config) { try secrets.delete(key) }
            }
            context.delete(record)
        }
        try context.save()
    }

    private static func headerKeys(_ keys: [SecretKey]) -> [SecretKey] {
        keys.filter { $0.account.hasPrefix("header.") }
    }

    /// Reorders servers to match `ids`.
    public func reorder(_ ids: [UUID]) throws {
        for (index, id) in ids.enumerated() {
            try record(id: id)?.sortOrder = index
        }
        try context.save()
    }

    private func record(id: UUID) throws -> ServerRecord? {
        var descriptor = FetchDescriptor<ServerRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

/// Device-local preferences (deliberately not synced).
public struct DeckhandPreferences: Sendable {
    public static let iCloudSyncKey = "deckhand.iCloudSync"
    private let suiteName: String?

    public init(suiteName: String? = nil) { self.suiteName = suiteName }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    /// iCloud sync of server configs and secrets. On by default.
    public var iCloudSync: Bool {
        get { defaults.object(forKey: Self.iCloudSyncKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.iCloudSyncKey) }
    }
}
