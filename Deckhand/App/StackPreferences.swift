import Foundation
import Observation
import DeckhandKit

/// Per-server choices about which stacks to show and which image updates to offer,
/// stored on this device (not synced). Stacks are identified by agent + name.
///
/// The decisions live in pure functions (`isHidden`, `showsUpdate`) so views and
/// `AppModel` agree on what the list, tiles and Update All should include.
@MainActor
@Observable
final class StackPreferences {
    /// One server's preferences. Missing or unknown fields fall back to defaults.
    struct ServerPreferences: Codable, Equatable, Sendable {
        var hidden: Set<String> = []
        var hidesUnmanaged = false
        /// Stacks whose updates are ignored until turned back on.
        var ignoredUpdates: Set<String> = []
        /// Stack → image digests skipped for that stack, so a newer digest shows again.
        var skippedUpdates: [String: Set<String>] = [:]
        var ignoresStoppedUpdates = false

        init() {}

        enum CodingKeys: String, CodingKey {
            case hidden, hidesUnmanaged, ignoredUpdates, skippedUpdates, ignoresStoppedUpdates
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            hidden = try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? []
            hidesUnmanaged = try c.decodeIfPresent(Bool.self, forKey: .hidesUnmanaged) ?? false
            ignoredUpdates = try c.decodeIfPresent(Set<String>.self, forKey: .ignoredUpdates) ?? []
            skippedUpdates = try c.decodeIfPresent([String: Set<String>].self, forKey: .skippedUpdates) ?? [:]
            ignoresStoppedUpdates = try c.decodeIfPresent(Bool.self, forKey: .ignoresStoppedUpdates) ?? false
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    private var servers: [String: ServerPreferences]

    nonisolated static let defaultKey = "deckhand.stackPreferences"

    init(defaults: UserDefaults = .standard, key: String = StackPreferences.defaultKey) {
        self.defaults = defaults
        self.key = key
        // Unreadable data (corrupt JSON, wrong shape) falls back to no preferences.
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: ServerPreferences].self, from: data) {
            servers = decoded
        } else {
            servers = [:]
        }
    }

    // MARK: Reading

    func isExplicitlyHidden(_ ref: StackRef, server: UUID) -> Bool {
        servers[server.uuidString]?.hidden.contains(Self.token(ref)) == true
    }

    /// Hidden by choice, or because unmanaged stacks are hidden and Dockge doesn't manage it.
    func isHidden(_ stack: StackSummary, server: UUID) -> Bool {
        if isExplicitlyHidden(stack.ref, server: server) { return true }
        return hidesUnmanaged(server: server) && !stack.isManagedByDockge
    }

    func hidesUnmanaged(server: UUID) -> Bool {
        servers[server.uuidString]?.hidesUnmanaged ?? false
    }

    func isIgnoringUpdates(_ ref: StackRef, server: UUID) -> Bool {
        servers[server.uuidString]?.ignoredUpdates.contains(Self.token(ref)) == true
    }

    func skippedDigests(for ref: StackRef, server: UUID) -> Set<String> {
        servers[server.uuidString]?.skippedUpdates[Self.token(ref)] ?? []
    }

    /// Whether all of `ref`'s current update digests are skipped. A stack with one skipped
    /// image and one new image still has an update to offer.
    func skipsCurrentUpdate(_ ref: StackRef, serviceUpdates: [ServiceUpdate], server: UUID) -> Bool {
        guard !serviceUpdates.isEmpty else { return false }
        let skipped = skippedDigests(for: ref, server: server)
        return serviceUpdates.allSatisfy { skipped.contains($0.digest) }
    }

    func ignoresStoppedUpdates(server: UUID) -> Bool {
        servers[server.uuidString]?.ignoresStoppedUpdates ?? false
    }

    /// Whether an update for `stack` should be offered: it's visible, not ignored, not stopped
    /// while stopped stacks are ignored, and at least one changed digest hasn't been skipped.
    func showsUpdate(_ stack: StackSummary, serviceUpdates: [ServiceUpdate], server: UUID) -> Bool {
        guard !isHidden(stack, server: server) else { return false }
        guard !isIgnoringUpdates(stack.ref, server: server) else { return false }
        if ignoresStoppedUpdates(server: server), !stack.status.isRunning { return false }
        let skipped = skippedDigests(for: stack.ref, server: server)
        return serviceUpdates.contains { !skipped.contains($0.digest) }
    }

    // MARK: Changing

    func setHidden(_ hidden: Bool, for ref: StackRef, server: UUID) {
        let token = Self.token(ref)
        mutate(server) { preferences in
            if hidden {
                preferences.hidden.insert(token)
            } else {
                preferences.hidden.remove(token)
            }
        }
    }

    func toggleHidden(_ ref: StackRef, server: UUID) {
        setHidden(!isExplicitlyHidden(ref, server: server), for: ref, server: server)
    }

    func setHidesUnmanaged(_ hides: Bool, server: UUID) {
        mutate(server) { $0.hidesUnmanaged = hides }
    }

    func setIgnoresUpdates(_ ignore: Bool, for ref: StackRef, server: UUID) {
        let token = Self.token(ref)
        mutate(server) { preferences in
            if ignore {
                preferences.ignoredUpdates.insert(token)
            } else {
                preferences.ignoredUpdates.remove(token)
            }
        }
    }

    func toggleIgnoresUpdates(_ ref: StackRef, server: UUID) {
        setIgnoresUpdates(!isIgnoringUpdates(ref, server: server), for: ref, server: server)
    }

    /// Skips the current update digests for `ref`; a digest not in the set (a newer image) shows again.
    func skipUpdate(_ ref: StackRef, digests: [String], server: UUID) {
        guard !digests.isEmpty else { return }
        let token = Self.token(ref)
        mutate(server) { preferences in
            preferences.skippedUpdates[token, default: []].formUnion(digests)
        }
    }

    /// Offers `ref`'s skipped update again.
    func clearSkipped(_ ref: StackRef, server: UUID) {
        let token = Self.token(ref)
        mutate(server) { preferences in
            preferences.skippedUpdates[token] = nil
        }
    }

    func setIgnoresStoppedUpdates(_ ignores: Bool, server: UUID) {
        mutate(server) { $0.ignoresStoppedUpdates = ignores }
    }

    /// Forgets a deleted stack's hidden, ignored and skipped entries, so a new stack
    /// with the same name starts fresh.
    func removeStack(_ ref: StackRef, server: UUID) {
        let token = Self.token(ref)
        mutate(server) { preferences in
            preferences.hidden.remove(token)
            preferences.ignoredUpdates.remove(token)
            preferences.skippedUpdates[token] = nil
        }
    }

    /// Forgets a deleted server's preferences.
    func removeAll(server: UUID) {
        guard servers[server.uuidString] != nil else { return }
        servers[server.uuidString] = nil
        persist()
    }

    // MARK: Storage

    private func mutate(_ server: UUID, _ change: (inout ServerPreferences) -> Void) {
        var preferences = servers[server.uuidString] ?? ServerPreferences()
        change(&preferences)
        if preferences == ServerPreferences() {
            servers[server.uuidString] = nil
        } else {
            servers[server.uuidString] = preferences
        }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        defaults.set(data, forKey: key)
    }

    private static func token(_ ref: StackRef) -> String { "\(ref.agent)/\(ref.name)" }
}
