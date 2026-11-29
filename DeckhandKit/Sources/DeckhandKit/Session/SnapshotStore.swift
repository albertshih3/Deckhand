import Foundation

/// The last stack list seen for a server, shown instantly on launch while reconnecting.
public struct StackSnapshot: Sendable, Hashable, Codable {
    public var savedAt: Date
    public var stacksByAgent: [String: [StackSummary]]

    public init(savedAt: Date, stacksByAgent: [String: [StackSummary]]) {
        self.savedAt = savedAt
        self.stacksByAgent = stacksByAgent
    }
}

public protocol SnapshotStore: Sendable {
    func load(server: UUID) -> StackSnapshot?
    func save(_ snapshot: StackSnapshot, server: UUID)
    func delete(server: UUID)
}

/// One JSON file per server in a directory (Application Support / Caches).
public struct FileSnapshotStore: SnapshotStore {
    public var directory: URL

    public init(directory: URL) { self.directory = directory }

    /// `Caches/Snapshots`: losing it only costs an instant first paint.
    public static func standard() -> FileSnapshotStore {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return FileSnapshotStore(directory: caches.appending(path: "Snapshots", directoryHint: .isDirectory))
    }

    private func url(_ server: UUID) -> URL { directory.appending(path: "\(server.uuidString).json") }

    public func load(server: UUID) -> StackSnapshot? {
        guard let data = try? Data(contentsOf: url(server)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(StackSnapshot.self, from: data)
    }

    public func save(_ snapshot: StackSnapshot, server: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(macOS)
        try? data.write(to: url(server), options: .atomic)
        #else
        try? data.write(to: url(server), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }

    public func delete(server: UUID) {
        try? FileManager.default.removeItem(at: url(server))
    }
}

/// For tests and previews.
public final class InMemorySnapshotStore: SnapshotStore, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [UUID: StackSnapshot] = [:]

    public init() {}

    public func load(server: UUID) -> StackSnapshot? { lock.withLock { snapshots[server] } }
    public func save(_ snapshot: StackSnapshot, server: UUID) { lock.withLock { snapshots[server] = snapshot } }
    public func delete(server: UUID) { lock.withLock { snapshots[server] = nil } }
}
