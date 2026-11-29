import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A GitHub repository named by an image's `org.opencontainers.image.source` label.
public struct GitHubRepository: Sendable, Hashable, Codable, CustomStringConvertible {
    public var owner: String
    public var name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    /// `https://github.com/owner/repo(.git)(/tree/…)` → owner/repo. Other hosts → nil.
    public init?(sourceURL: String) {
        var text = sourceURL.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("git+") { text.removeFirst(4) }
        guard let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host()?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.path().split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        var name = parts[1]
        if name.hasSuffix(".git") { name.removeLast(4) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard !parts[0].isEmpty, !name.isEmpty,
              (parts[0] + name).unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else { return nil }
        self.init(owner: parts[0], name: name)
    }

    public var description: String { "\(owner)/\(name)" }
    public var url: URL { URL(string: "https://github.com/\(owner)/\(name)")! }
}

/// A GitHub release.
public struct GitHubRelease: Sendable, Hashable, Codable, Identifiable {
    public var id: Int
    public var tagName: String
    public var name: String?
    public var body: String?
    public var htmlURL: URL
    public var publishedAt: Date?
    public var prerelease: Bool

    public init(id: Int, tagName: String, name: String? = nil, body: String? = nil, htmlURL: URL, publishedAt: Date? = nil, prerelease: Bool = false) {
        self.id = id
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.prerelease = prerelease
    }

    enum CodingKeys: String, CodingKey {
        case id, name, body, prerelease
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
    }

    public var title: String { (name?.isEmpty == false ? name : nil) ?? tagName }

    /// The release for `version` (`1.2.3` matches `v1.2.3`), else the newest stable one.
    public static func best(in releases: [GitHubRelease], version: String?) -> GitHubRelease? {
        if let version {
            let bare = version.hasPrefix("v") ? String(version.dropFirst()) : version
            if let match = releases.first(where: { $0.tagName == version || $0.tagName == bare || $0.tagName == "v" + bare }) {
                return match
            }
        }
        return releases.first { !$0.prerelease } ?? releases.first
    }
}

/// Recent releases from the GitHub API without signing in (60 requests an hour). Responses are
/// cached with their ETag; a 304 doesn't count against the limit.
public actor GitHubReleasesClient {
    public struct CacheEntry: Sendable, Hashable, Codable {
        public var etag: String?
        public var releases: [GitHubRelease]
        public var fetchedAt: Date
    }

    private let fetcher: any HTTPFetching
    public private(set) var cache: [GitHubRepository: CacheEntry]
    /// Cached answers younger than this are used without asking GitHub.
    private let freshness: TimeInterval

    public init(fetcher: any HTTPFetching = URLSessionFetcher(), cache: [GitHubRepository: CacheEntry] = [:], freshness: TimeInterval = 3600) {
        self.fetcher = fetcher
        self.cache = cache
        self.freshness = freshness
    }

    public func releases(for repository: GitHubRepository, now: Date = Date()) async throws -> [GitHubRelease] {
        if let entry = cache[repository], now.timeIntervalSince(entry.fetchedAt) < freshness { return entry.releases }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository.owner)/\(repository.name)/releases?per_page=10")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag = cache[repository]?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        let (data, response) = try await fetcher.data(for: request)
        switch response.statusCode {
        case 304:
            guard var entry = cache[repository] else { throw RegistryError.unexpectedResponse("304 without cache") }
            entry.fetchedAt = now
            cache[repository] = entry
            return entry.releases
        case 200:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard data.count <= RegistryClient.maxDocumentSize, let releases = try? decoder.decode([GitHubRelease].self, from: data) else {
                throw RegistryError.unexpectedResponse("bad releases JSON")
            }
            cache[repository] = CacheEntry(etag: response.value(forHTTPHeaderField: "ETag"), releases: releases, fetchedAt: now)
            return releases
        case 403, 429:
            // Out of unauthenticated requests: serve what we have.
            if let entry = cache[repository] { return entry.releases }
            throw RegistryError.rateLimited
        case 404:
            throw RegistryError.notFound
        default:
            throw RegistryError.unexpectedResponse("HTTP \(response.statusCode)")
        }
    }
}

/// Where update checks get their facts: the live registries and GitHub, or the demo.
public protocol ImageUpdateSource: Sendable {
    func digest(for image: ImageReference) async throws -> String
    func source(for image: ImageReference, digest: String) async throws -> ImageSource
    func releases(for repository: GitHubRepository) async throws -> [GitHubRelease]
}

/// Registries + GitHub over the network.
public struct LiveImageUpdateSource: ImageUpdateSource {
    public let registry: RegistryClient
    public let github: GitHubReleasesClient

    public init(registry: RegistryClient = RegistryClient(), github: GitHubReleasesClient = GitHubReleasesClient()) {
        self.registry = registry
        self.github = github
    }

    public func digest(for image: ImageReference) async throws -> String { try await registry.digest(for: image) }
    public func source(for image: ImageReference, digest: String) async throws -> ImageSource { try await registry.source(for: image, digest: digest) }
    public func releases(for repository: GitHubRepository) async throws -> [GitHubRelease] { try await github.releases(for: repository) }
}
