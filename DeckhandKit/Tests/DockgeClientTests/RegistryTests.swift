import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DockgeClient

/// Canned HTTP replies, matched by method and URL prefix; records every request.
final class FakeFetcher: HTTPFetching, @unchecked Sendable {
    struct Reply { var status: Int; var headers: [String: String] = [:]; var body: Data = Data() }
    private let lock = NSLock()
    private var routes: [(String, String, (URLRequest) -> Reply)] = []
    private(set) var requests: [URLRequest] = []

    func on(_ method: String, _ prefix: String, _ reply: @escaping (URLRequest) -> Reply) {
        lock.withLock { routes.append((method, prefix, reply)) }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let route = lock.withLock { () -> ((URLRequest) -> Reply)? in
            requests.append(request)
            return routes.last { (request.httpMethod ?? "GET") == $0.0 && request.url!.absoluteString.hasPrefix($0.1) }?.2
        }
        let reply = route?(request) ?? Reply(status: 404)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        return (reply.body, response)
    }
}

let sampleDigest = "sha256:" + String(repeating: "a", count: 64)
let otherDigest = "sha256:" + String(repeating: "b", count: 64)

@Suite struct ImageReferenceTests {
    @Test(arguments: [
        ("nginx", "registry-1.docker.io", "library/nginx", "latest"),
        ("nginx:alpine", "registry-1.docker.io", "library/nginx", "alpine"),
        ("jellyfin/jellyfin:latest", "registry-1.docker.io", "jellyfin/jellyfin", "latest"),
        ("docker.io/library/redis:7", "registry-1.docker.io", "library/redis", "7"),
        ("ghcr.io/immich-app/immich-server:release", "ghcr.io", "immich-app/immich-server", "release"),
        ("lscr.io/linuxserver/sonarr", "lscr.io", "linuxserver/sonarr", "latest"),
        ("localhost:5000/app:1.0", "localhost:5000", "app", "1.0"),
        ("registry.example.com:8443/team/app:v2", "registry.example.com:8443", "team/app", "v2"),
    ])
    func parses(text: String, registry: String, repository: String, tag: String) throws {
        let image = try #require(ImageReference(text))
        #expect(image.registry == registry)
        #expect(image.repository == repository)
        #expect(image.tag == tag)
        #expect(!image.isPinned)
    }

    @Test func pinnedDigest() throws {
        let image = try #require(ImageReference("redis:7@\(sampleDigest)"))
        #expect(image.isPinned)
        #expect(image.reference == sampleDigest)
    }

    @Test(arguments: ["", "${IMAGE}", "nginx:${TAG}", "Nginx", "a b", "nginx:-bad", "redis@sha256:short", "ghcr.io//x"])
    func rejects(text: String) {
        #expect(ImageReference(text) == nil)
    }

    @Test func description() {
        #expect(ImageReference("nginx")?.description == "docker.io/library/nginx:latest")
        #expect(ImageReference("ghcr.io/a/b:1")?.description == "ghcr.io/a/b:1")
    }
}

@Suite struct BearerChallengeTests {
    @Test func parsesDockerHub() throws {
        let challenge = try #require(BearerChallenge(header: #"Bearer realm="https://auth.docker.io/token",service="registry.docker.io",scope="repository:library/nginx:pull""#))
        #expect(challenge.realm.absoluteString == "https://auth.docker.io/token")
        #expect(challenge.service == "registry.docker.io")
        #expect(challenge.scope == "repository:library/nginx:pull")
    }

    @Test func refusesPlainHTTPRealmAndBasic() {
        #expect(BearerChallenge(header: #"Bearer realm="http://evil/token""#) == nil)
        #expect(BearerChallenge(header: #"Basic realm="Registry""#) == nil)
    }
}

@Suite struct RegistryClientTests {
    let image = ImageReference("nginx:alpine")!

    func authenticatedRegistry() -> FakeFetcher {
        let fetcher = FakeFetcher()
        fetcher.on("GET", "https://auth.docker.io/token") { _ in .init(status: 200, body: Data(#"{"token":"anon"}"#.utf8)) }
        fetcher.on("HEAD", "https://registry-1.docker.io/v2/library/nginx/manifests/alpine") { request in
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer anon" else {
                return .init(status: 401, headers: ["WWW-Authenticate": #"Bearer realm="https://auth.docker.io/token",service="registry.docker.io",scope="repository:library/nginx:pull""#])
            }
            return .init(status: 200, headers: ["Docker-Content-Digest": sampleDigest])
        }
        return fetcher
    }

    @Test func fetchesDigestWithAnonymousToken() async throws {
        let fetcher = authenticatedRegistry()
        let client = RegistryClient(fetcher: fetcher)
        #expect(try await client.digest(for: image) == sampleDigest)
        // The token is reused for the next check.
        #expect(try await client.digest(for: image) == sampleDigest)
        #expect(fetcher.requests.filter { $0.url?.host() == "auth.docker.io" }.count == 1)
        let token = try #require(fetcher.requests.first { $0.url?.host() == "auth.docker.io" })
        #expect(token.url?.query()?.contains("scope=repository:library/nginx:pull") == true)
        #expect(token.value(forHTTPHeaderField: "Authorization") == nil)
        let head = try #require(fetcher.requests.last)
        #expect(head.httpMethod == "HEAD")
        #expect(head.value(forHTTPHeaderField: "Accept")?.contains("application/vnd.oci.image.index.v1+json") == true)
    }

    @Test func privateImagesAreUnauthorized() async {
        let fetcher = FakeFetcher()
        fetcher.on("HEAD", "https://registry-1.docker.io/") { _ in .init(status: 401, headers: ["WWW-Authenticate": #"Basic realm="x""#]) }
        await #expect(throws: RegistryError.unauthorized) { try await RegistryClient(fetcher: fetcher).digest(for: image) }
    }

    @Test func rateLimitIsReported() async {
        let fetcher = FakeFetcher()
        fetcher.on("HEAD", "https://registry-1.docker.io/") { _ in .init(status: 429) }
        await #expect(throws: RegistryError.rateLimited) { try await RegistryClient(fetcher: fetcher).digest(for: image) }
    }

    @Test func missingOrBogusDigestHeader() async {
        let fetcher = FakeFetcher()
        fetcher.on("HEAD", "https://registry-1.docker.io/") { _ in .init(status: 200, headers: ["Docker-Content-Digest": "nope"]) }
        await #expect(throws: RegistryError.noDigest) { try await RegistryClient(fetcher: fetcher).digest(for: image) }
    }

    @Test func readsSourceLabelsThroughIndexAndConfig() async throws {
        let fetcher = FakeFetcher()
        let platform = "sha256:" + String(repeating: "c", count: 64)
        let config = "sha256:" + String(repeating: "d", count: 64)
        fetcher.on("GET", "https://ghcr.io/v2/immich-app/immich-server/manifests/\(sampleDigest)") { _ in
            .init(status: 200, body: Data(#"{"manifests":[{"digest":"\#(platform)","platform":{"os":"linux","architecture":"amd64"}}]}"#.utf8))
        }
        fetcher.on("GET", "https://ghcr.io/v2/immich-app/immich-server/manifests/\(platform)") { _ in
            .init(status: 200, body: Data(#"{"config":{"digest":"\#(config)"}}"#.utf8))
        }
        fetcher.on("GET", "https://ghcr.io/v2/immich-app/immich-server/blobs/\(config)") { _ in
            .init(status: 200, body: Data(#"{"config":{"Labels":{"org.opencontainers.image.source":"https://github.com/immich-app/immich","org.opencontainers.image.version":"v1.120.0"}}}"#.utf8))
        }
        let client = RegistryClient(fetcher: fetcher)
        let image = ImageReference("ghcr.io/immich-app/immich-server:release")!
        let source = try await client.source(for: image, digest: sampleDigest)
        #expect(source == ImageSource(sourceURL: "https://github.com/immich-app/immich", version: "v1.120.0"))
        // Cached by digest.
        _ = try await client.source(for: image, digest: sampleDigest)
        #expect(fetcher.requests.count == 3)
    }
}

@Suite struct GitHubReleasesTests {
    @Test(arguments: [
        ("https://github.com/immich-app/immich", "immich-app/immich"),
        ("https://github.com/jellyfin/jellyfin.git", "jellyfin/jellyfin"),
        ("git+https://github.com/a/b/tree/main/docker", "a/b"),
    ])
    func parsesRepository(url: String, expected: String) {
        #expect(GitHubRepository(sourceURL: url)?.description == expected)
    }

    @Test(arguments: ["https://gitlab.com/a/b", "https://github.com/onlyowner", "ftp://github.com/a/b", "https://github.com/a/b%20c"])
    func rejectsRepository(url: String) {
        #expect(GitHubRepository(sourceURL: url) == nil)
    }

    let releasesJSON = Data(#"[{"id":2,"tag_name":"v1.121.0-rc","name":"RC","body":"rc","html_url":"https://github.com/a/b/releases/2","published_at":"2026-11-20T10:00:00Z","prerelease":true},{"id":1,"tag_name":"v1.120.0","name":"v1.120.0","body":"Notes","html_url":"https://github.com/a/b/releases/1","published_at":"2026-11-10T10:00:00Z","prerelease":false}]"#.utf8)

    @Test func usesETagAndServesCacheOn304() async throws {
        let fetcher = FakeFetcher()
        fetcher.on("GET", "https://api.github.com/repos/a/b/releases") { request in
            request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" ? .init(status: 304) : .init(status: 200, headers: ["ETag": "\"v1\""], body: releasesJSON)
        }
        let client = GitHubReleasesClient(fetcher: fetcher, freshness: 0)
        let repo = GitHubRepository(owner: "a", name: "b")
        let first = try await client.releases(for: repo)
        let second = try await client.releases(for: repo)
        #expect(first == second)
        #expect(first.count == 2)
        #expect(fetcher.requests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
    }

    @Test func freshCacheSkipsTheNetworkAndRateLimitServesCache() async throws {
        let fetcher = FakeFetcher()
        fetcher.on("GET", "https://api.github.com/") { _ in .init(status: 200, headers: ["ETag": "x"], body: releasesJSON) }
        let client = GitHubReleasesClient(fetcher: fetcher, freshness: 3600)
        let repo = GitHubRepository(owner: "a", name: "b")
        _ = try await client.releases(for: repo)
        _ = try await client.releases(for: repo)
        #expect(fetcher.requests.count == 1)
        fetcher.on("GET", "https://api.github.com/") { _ in .init(status: 403) }
        #expect(try await client.releases(for: repo, now: Date().addingTimeInterval(7200)).count == 2)
    }

    @Test func picksMatchingVersionElseLatestStable() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let releases = try decoder.decode([GitHubRelease].self, from: releasesJSON)
        #expect(GitHubRelease.best(in: releases, version: "1.120.0")?.id == 1)
        #expect(GitHubRelease.best(in: releases, version: "v1.121.0-rc")?.id == 2)
        #expect(GitHubRelease.best(in: releases, version: nil)?.id == 1)
    }
}
