import Foundation
import Observation
import DockgeClient

/// A service whose image tag now points at a different digest than when Deckhand last saw it pulled.
public struct ServiceUpdate: Sendable, Hashable, Identifiable {
    public var service: String
    public var image: ImageReference
    /// The registry's current digest.
    public var digest: String
    public var id: String { service }

    public init(service: String, image: ImageReference, digest: String) {
        self.service = service
        self.image = image
        self.digest = digest
    }
}

/// The GitHub release that goes with an update.
public struct ReleaseNote: Sendable, Hashable, Identifiable {
    public var repository: GitHubRepository
    public var release: GitHubRelease
    public var id: String { repository.description }

    public init(repository: GitHubRepository, release: GitHubRelease) {
        self.repository = repository
        self.release = release
    }
}

/// Registry digests Deckhand last saw for each stack's images ("baselines").
public protocol UpdateBaselineStore: Sendable {
    func load() -> [String: String]
    func save(_ baselines: [String: String])
}

/// JSON in Application Support.
public struct FileUpdateBaselineStore: UpdateBaselineStore {
    public var url: URL

    public init(url: URL) { self.url = url }

    public static func standard() -> FileUpdateBaselineStore {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return FileUpdateBaselineStore(url: base.appending(path: "image-baselines.json"))
    }

    public func load() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    public func save(_ baselines: [String: String]) {
        guard let data = try? JSONEncoder().encode(baselines) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

public final class InMemoryUpdateBaselineStore: UpdateBaselineStore, @unchecked Sendable {
    private let lock = NSLock()
    private var baselines: [String: String]

    public init(_ baselines: [String: String] = [:]) { self.baselines = baselines }

    public func load() -> [String: String] { lock.withLock { baselines } }
    public func save(_ baselines: [String: String]) { lock.withLock { self.baselines = baselines } }
}

/// Finds stacks whose images have newer builds, without the v2 companion.
///
/// Dockge 1.5.0 doesn't expose local image digests, so Deckhand compares the registry's digest
/// for each image tag with a **baseline**: the digest it saw when the stack was last updated
/// through Deckhand, or when it first checked the image. A different digest means an update.
/// (An image already outdated when first checked isn't flagged until the next upstream release.)
@MainActor
@Observable
public final class UpdateChecker {
    public private(set) var updates: [UUID: [StackRef: [ServiceUpdate]]] = [:]
    public private(set) var releaseNotes: [UUID: [StackRef: [ReleaseNote]]] = [:]
    public private(set) var checking: Set<UUID> = []
    public private(set) var lastChecked: [UUID: Date] = [:]
    /// Automatic checks (on foreground) run at most this often.
    public var minimumInterval: TimeInterval = 6 * 3600

    @ObservationIgnored private let source: any ImageUpdateSource
    @ObservationIgnored private let store: any UpdateBaselineStore
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var baselines: [String: String]
    /// Each stack's (service, image) pairs from the last check.
    @ObservationIgnored private var images: [UUID: [StackRef: [(service: String, image: ImageReference)]]] = [:]

    public init(source: any ImageUpdateSource, baselines: any UpdateBaselineStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source
        self.store = baselines
        self.now = now
        self.baselines = baselines.load()
    }

    nonisolated public static func baselineKey(server: UUID, ref: StackRef, image: ImageReference) -> String {
        "\(server.uuidString)|\(ref.agent)/\(ref.name)|\(image.description)"
    }

    // MARK: Reading

    /// Stacks with updates on `server`, by name.
    public func stacksWithUpdates(server: UUID) -> [StackRef] {
        (updates[server] ?? [:]).filter { !$0.value.isEmpty }.keys.sorted { $0.name < $1.name }
    }

    public func updates(for ref: StackRef, server: UUID) -> [ServiceUpdate] {
        updates[server]?[ref] ?? []
    }

    public func releaseNotes(for ref: StackRef, server: UUID) -> [ReleaseNote] {
        releaseNotes[server]?[ref] ?? []
    }

    public func isChecking(_ server: UUID) -> Bool { checking.contains(server) }

    // MARK: Checking

    /// Checks unless the last check of this server was less than `minimumInterval` ago.
    public func checkIfDue(_ session: ServerSession) async {
        if let last = lastChecked[session.id], now().timeIntervalSince(last) < minimumInterval { return }
        await check(session)
    }

    /// Reads every stack's compose file, asks the registries for each image's digest, and
    /// compares with the baselines. Stops asking registries after a rate limit.
    public func check(_ session: ServerSession) async {
        let server = session.id
        // Wait for the stack list: checking an empty list would count as a check.
        guard session.isConnected, session.hasReceivedStackList, !checking.contains(server) else { return }
        checking.insert(server)
        defer { checking.remove(server) }

        var stackImages: [StackRef: [(service: String, image: ImageReference)]] = [:]
        for stack in session.stacks where stack.isManagedByDockge {
            guard let detail = try? await session.stackDetail(stack.ref) else { continue }
            stackImages[stack.ref] = Self.images(in: detail)
        }

        var digests: [ImageReference: String] = [:]
        var rateLimited = false
        var found: [StackRef: [ServiceUpdate]] = [:]
        for (ref, entries) in stackImages {
            for entry in entries {
                if digests[entry.image] == nil, !rateLimited {
                    do {
                        digests[entry.image] = try await source.digest(for: entry.image)
                    } catch RegistryError.rateLimited {
                        rateLimited = true
                    } catch {
                        continue
                    }
                }
                guard let digest = digests[entry.image] else { continue }
                let key = Self.baselineKey(server: server, ref: ref, image: entry.image)
                if let baseline = baselines[key] {
                    if baseline != digest { found[ref, default: []].append(ServiceUpdate(service: entry.service, image: entry.image, digest: digest)) }
                } else {
                    baselines[key] = digest
                }
            }
        }
        store.save(baselines)
        images[server] = stackImages
        updates[server] = found
        lastChecked[server] = now()
        await loadReleaseNotes(server: server)
    }

    /// Call after `ref` was updated or deployed: its images now match the registry.
    public func markUpdated(_ ref: StackRef, server: UUID) async {
        for entry in images[server]?[ref] ?? [] {
            let key = Self.baselineKey(server: server, ref: ref, image: entry.image)
            if let digest = try? await source.digest(for: entry.image) {
                baselines[key] = digest
            } else if let pending = updates[server]?[ref]?.first(where: { $0.image == entry.image }) {
                baselines[key] = pending.digest
            }
        }
        store.save(baselines)
        updates[server]?[ref] = nil
        releaseNotes[server]?[ref] = nil
    }

    /// Release notes for each stack with updates, one per GitHub repository.
    private func loadReleaseNotes(server: UUID) async {
        var notes: [StackRef: [ReleaseNote]] = [:]
        for (ref, serviceUpdates) in updates[server] ?? [:] {
            var seen = Set<GitHubRepository>()
            for update in serviceUpdates {
                guard let imageSource = try? await source.source(for: update.image, digest: update.digest),
                      let url = imageSource.sourceURL, let repository = GitHubRepository(sourceURL: url),
                      seen.insert(repository).inserted,
                      let releases = try? await source.releases(for: repository),
                      let release = GitHubRelease.best(in: releases, version: imageSource.version) else { continue }
                notes[ref, default: []].append(ReleaseNote(repository: repository, release: release))
            }
        }
        releaseNotes[server] = notes
    }

    /// Each service's image, with `.env` variables substituted. Pinned or unparsable images are skipped.
    nonisolated static func images(in detail: StackDetail) -> [(service: String, image: ImageReference)] {
        let environment = Dictionary(EnvFile(detail.composeENV).variables.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
        return ComposeOverview(yaml: detail.composeYAML).services.compactMap { service in
            guard let text = service.image,
                  let image = ImageReference(ComposeInterpolation.resolve(text, environment: environment)),
                  !image.isPinned else { return nil }
            return (service.name, image)
        }
    }
}
