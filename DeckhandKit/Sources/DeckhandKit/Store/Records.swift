import Foundation
import SwiftData

// SwiftData records, kept CloudKit-compatible: every property has a default or is
// optional, relationships are optional, and there are no unique constraints.
// CloudKit can deliver duplicates of a record; `ServerStore` de-duplicates by `id`.

@Model
public final class ServerRecord {
    public var id: UUID = UUID()
    public var name: String = ""
    public var selectionModeRaw: String = EndpointSelectionMode.automatic.rawValue
    public var sortOrder: Int = 0
    public var createdAt: Date = Date()
    /// Reserved for the optional v2 companion service.
    public var companionURLString: String?
    @Relationship(deleteRule: .cascade, inverse: \EndpointRecord.server)
    public var endpoints: [EndpointRecord]? = []

    public init(id: UUID = UUID(), name: String = "") {
        self.id = id
        self.name = name
    }
}

@Model
public final class EndpointRecord {
    public var id: UUID = UUID()
    public var kindRaw: String = EndpointConfig.Kind.local.rawValue
    public var urlString: String = ""
    public var wifiNames: [String] = []
    public var headerPresetRaw: String = EndpointConfig.HeaderPreset.none.rawValue
    public var customHeaderNames: [String] = []
    public var order: Int = 0
    public var server: ServerRecord?

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

// MARK: - Mapping

extension ServerRecord {
    var config: ServerConfig? {
        let endpoints = (self.endpoints ?? [])
            .sorted { $0.order < $1.order }
            .compactMap(\.config)
        return ServerConfig(
            id: id,
            name: name,
            endpoints: endpoints,
            selectionMode: EndpointSelectionMode(rawValue: selectionModeRaw) ?? .automatic,
            sortOrder: sortOrder
        )
    }

    func apply(_ config: ServerConfig, in context: ModelContext) {
        name = config.name
        selectionModeRaw = config.selectionMode.rawValue
        sortOrder = config.sortOrder

        var existing = Dictionary((endpoints ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var updated: [EndpointRecord] = []
        for (index, endpoint) in config.endpoints.enumerated() {
            let record = existing.removeValue(forKey: endpoint.id) ?? {
                let record = EndpointRecord(id: endpoint.id)
                context.insert(record)
                return record
            }()
            record.apply(endpoint, order: index)
            updated.append(record)
        }
        for orphan in existing.values { context.delete(orphan) }
        endpoints = updated
    }
}

extension EndpointRecord {
    var config: EndpointConfig? {
        guard let url = URL(string: urlString) else { return nil }
        return EndpointConfig(
            id: id,
            kind: EndpointConfig.Kind(rawValue: kindRaw) ?? .local,
            url: url,
            wifiNames: wifiNames,
            headerPreset: EndpointConfig.HeaderPreset(rawValue: headerPresetRaw) ?? .none,
            customHeaderNames: customHeaderNames
        )
    }

    func apply(_ config: EndpointConfig, order: Int) {
        kindRaw = config.kind.rawValue
        urlString = config.url.absoluteString
        wifiNames = config.wifiNames
        headerPresetRaw = config.headerPreset.rawValue
        customHeaderNames = config.customHeaderNames
        self.order = order
    }
}
