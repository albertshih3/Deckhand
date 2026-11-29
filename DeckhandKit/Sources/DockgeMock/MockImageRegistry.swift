import Foundation
import DockgeClient

/// Registries and GitHub for the demo: fixed digests, labels and releases, no network.
public actor MockImageRegistry: ImageUpdateSource {
    private var digests: [String: String]
    private var sources: [String: ImageSource]
    private var releases: [GitHubRepository: [GitHubRelease]]

    public init(digests: [String: String] = [:], sources: [String: ImageSource] = [:], releases: [GitHubRepository: [GitHubRelease]] = [:]) {
        self.digests = digests
        self.sources = sources
        self.releases = releases
    }

    /// A stable fake digest for `seed`.
    public static func digest(_ seed: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let hex = String(hash, radix: 16)
        return "sha256:" + String(repeating: hex, count: 64 / max(1, hex.count) + 1).prefix(64)
    }

    public func setDigest(_ digest: String, for image: String) {
        if let reference = ImageReference(image) { digests[reference.description] = digest }
    }

    public func digest(for image: ImageReference) async throws -> String {
        digests[image.description] ?? Self.digest(image.description)
    }

    public func source(for image: ImageReference, digest: String) async throws -> ImageSource {
        sources[image.description] ?? ImageSource()
    }

    public func releases(for repository: GitHubRepository) async throws -> [GitHubRelease] {
        releases[repository] ?? []
    }

    /// The demo's images, with GitHub sources and releases for immich and jellyfin.
    public static func demo() -> MockImageRegistry {
        let immich = GitHubRepository(owner: "immich-app", name: "immich")
        let jellyfin = GitHubRepository(owner: "jellyfin", name: "jellyfin")
        let date = { (text: String) in ISO8601DateFormatter().date(from: text) }
        return MockImageRegistry(
            sources: [
                "ghcr.io/immich-app/immich-server:release": ImageSource(sourceURL: "https://github.com/immich-app/immich", version: "v1.121.0"),
                "ghcr.io/immich-app/immich-machine-learning:release": ImageSource(sourceURL: "https://github.com/immich-app/immich", version: "v1.121.0"),
                "docker.io/jellyfin/jellyfin:latest": ImageSource(sourceURL: "https://github.com/jellyfin/jellyfin", version: "10.11.3"),
            ],
            releases: [
                immich: [GitHubRelease(
                    id: 1, tagName: "v1.121.0", name: "v1.121.0",
                    body: "### Highlights\n- Faster thumbnail generation\n- Improved face recognition accuracy\n- Album sharing fixes\n\n### Bug fixes\n- Fixed a crash when uploading large videos",
                    htmlURL: URL(string: "https://github.com/immich-app/immich/releases/tag/v1.121.0")!,
                    publishedAt: date("2026-11-26T18:00:00Z")
                )],
                jellyfin: [GitHubRelease(
                    id: 2, tagName: "v10.11.3", name: "10.11.3",
                    body: "- Fix subtitle burn-in for HEVC\n- Improve library scan performance\n- Security fixes",
                    htmlURL: URL(string: "https://github.com/jellyfin/jellyfin/releases/tag/v10.11.3")!,
                    publishedAt: date("2026-11-24T12:00:00Z")
                )],
            ]
        )
    }

    /// Images the demo reports updates for: their baselines are "older" digests.
    public static let demoOutdatedImages = [
        "ghcr.io/immich-app/immich-server:release",
        "ghcr.io/immich-app/immich-machine-learning:release",
        "jellyfin/jellyfin:latest",
    ]
}
