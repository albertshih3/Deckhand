import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A bearer challenge from `WWW-Authenticate`: `Bearer realm="…",service="…",scope="…"`.
public struct BearerChallenge: Sendable, Hashable {
    public var realm: URL
    public var service: String?
    public var scope: String?

    public init?(header: String) {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bearer ") else { return nil }
        var parameters: [String: String] = [:]
        var rest = Substring(trimmed.dropFirst(7))
        while !rest.isEmpty {
            rest = rest.drop(while: { $0 == " " || $0 == "," })
            guard let equals = rest.firstIndex(of: "=") else { break }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            rest = rest[rest.index(after: equals)...]
            var value = ""
            if rest.first == "\"" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: "\"") ?? rest.endIndex
                value = String(rest[..<end])
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                value = rest[..<end].trimmingCharacters(in: .whitespaces)
                rest = rest[end...]
            }
            parameters[key] = value
        }
        // Tokens are only fetched over https.
        guard let realmText = parameters["realm"], let realm = URL(string: realmText), realm.scheme?.lowercased() == "https",
              realm.host() != nil else { return nil }
        self.realm = realm
        service = parameters["service"]
        scope = parameters["scope"]
    }
}

/// Labels Deckhand reads from an image's config.
public struct ImageSource: Sendable, Hashable, Codable {
    /// `org.opencontainers.image.source`, e.g. `https://github.com/immich-app/immich`.
    public var sourceURL: String?
    /// `org.opencontainers.image.version`, e.g. `v1.120.0`.
    public var version: String?

    public init(sourceURL: String? = nil, version: String? = nil) {
        self.sourceURL = sourceURL
        self.version = version
    }
}

/// Reads public images from OCI / Docker v2 registries (Docker Hub, GHCR, Quay, lscr.io, …)
/// with anonymous bearer tokens. Digest checks use `HEAD`, which Docker Hub doesn't count
/// against its pull rate limit.
public actor RegistryClient {
    static let manifestTypes = [
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.docker.distribution.manifest.v2+json",
        "application/vnd.oci.image.manifest.v1+json",
    ].joined(separator: ", ")
    /// Largest manifest or config Deckhand will read.
    static let maxDocumentSize = 4 * 1024 * 1024

    private let fetcher: any HTTPFetching
    private var tokens: [String: String] = [:]
    private var sources: [String: ImageSource] = [:]

    public init(fetcher: any HTTPFetching = URLSessionFetcher()) {
        self.fetcher = fetcher
    }

    /// The digest the registry serves for the image's tag now (the manifest list's digest for
    /// multi-platform images, as `docker pull` records it).
    public func digest(for image: ImageReference) async throws -> String {
        let (_, response) = try await send(image, path: "manifests/\(image.reference)", method: "HEAD", accept: Self.manifestTypes)
        guard let digest = response.value(forHTTPHeaderField: "Docker-Content-Digest"), ImageReference.isValidDigest(digest) else {
            throw RegistryError.noDigest
        }
        return digest
    }

    /// Source repository and version labels for `digest`. Cached: a digest never changes.
    public func source(for image: ImageReference, digest: String) async throws -> ImageSource {
        let key = "\(image.registry)/\(image.repository)@\(digest)"
        if let cached = sources[key] { return cached }
        var source = ImageSource()
        var manifest = try await document(image, path: "manifests/\(digest)", accept: Self.manifestTypes)
        Self.apply(annotations: manifest["annotations"] as? [String: Any], to: &source)
        if let manifests = manifest["manifests"] as? [[String: Any]] {
            // A multi-platform index: read one Linux image's manifest.
            let chosen = manifests.first { entry in
                let platform = entry["platform"] as? [String: Any]
                return platform?["os"] as? String == "linux" && platform?["architecture"] as? String != "unknown"
            } ?? manifests.first
            if let platformDigest = chosen?["digest"] as? String, ImageReference.isValidDigest(platformDigest) {
                manifest = try await document(image, path: "manifests/\(platformDigest)", accept: Self.manifestTypes)
                Self.apply(annotations: manifest["annotations"] as? [String: Any], to: &source)
            }
        }
        if source.sourceURL == nil || source.version == nil,
           let config = manifest["config"] as? [String: Any], let configDigest = config["digest"] as? String,
           ImageReference.isValidDigest(configDigest) {
            let blob = try await document(image, path: "blobs/\(configDigest)", accept: "*/*")
            let labels = (blob["config"] as? [String: Any])?["Labels"] as? [String: Any]
            Self.apply(annotations: labels, to: &source)
        }
        sources[key] = source
        return source
    }

    private static func apply(annotations: [String: Any]?, to source: inout ImageSource) {
        guard let annotations else { return }
        if source.sourceURL == nil { source.sourceURL = annotations["org.opencontainers.image.source"] as? String }
        if source.version == nil { source.version = annotations["org.opencontainers.image.version"] as? String }
    }

    // MARK: HTTP

    private func document(_ image: ImageReference, path: String, accept: String) async throws -> [String: Any] {
        let (data, _) = try await send(image, path: path, method: "GET", accept: accept)
        guard data.count <= Self.maxDocumentSize,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RegistryError.unexpectedResponse("bad JSON for \(path)")
        }
        return object
    }

    private func send(_ image: ImageReference, path: String, method: String, accept: String) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: "https://\(image.registry)/v2/\(image.repository)/\(path)") else {
            throw RegistryError.unexpectedResponse("bad URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let tokenKey = "\(image.registry)/\(image.repository)"
        if let token = tokens[tokenKey] { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        var (data, response) = try await fetcher.data(for: request)
        if response.statusCode == 401 {
            guard let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
                  let challenge = BearerChallenge(header: header) else { throw RegistryError.unauthorized }
            let token = try await fetchToken(challenge, repository: image.repository)
            tokens[tokenKey] = token
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            (data, response) = try await fetcher.data(for: request)
        }
        try Self.check(response)
        return (data, response)
    }

    private func fetchToken(_ challenge: BearerChallenge, repository: String) async throws -> String {
        guard var components = URLComponents(url: challenge.realm, resolvingAgainstBaseURL: false) else {
            throw RegistryError.unauthorized
        }
        var items = components.queryItems ?? []
        if let service = challenge.service { items.append(URLQueryItem(name: "service", value: service)) }
        items.append(URLQueryItem(name: "scope", value: challenge.scope ?? "repository:\(repository):pull"))
        components.queryItems = items
        guard let url = components.url else { throw RegistryError.unauthorized }
        let (data, response) = try await fetcher.data(for: URLRequest(url: url))
        if response.statusCode == 401 || response.statusCode == 403 { throw RegistryError.unauthorized }
        try Self.check(response)
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let token = (object?["token"] as? String) ?? (object?["access_token"] as? String), !token.isEmpty,
              HTTPHeader.isValidValue(token) else { throw RegistryError.unauthorized }
        return token
    }

    static func check(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401, 403: throw RegistryError.unauthorized
        case 404: throw RegistryError.notFound
        case 429: throw RegistryError.rateLimited
        default: throw RegistryError.unexpectedResponse("HTTP \(response.statusCode)")
        }
    }
}
