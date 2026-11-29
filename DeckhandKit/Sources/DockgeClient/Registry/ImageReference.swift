import Foundation

/// A container image as written in a compose file (`nginx:alpine`,
/// `ghcr.io/immich-app/immich-server:release`, `redis@sha256:…`), normalised the way Docker does.
public struct ImageReference: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Registry host (and port). Docker Hub is `registry-1.docker.io`.
    public var registry: String
    /// Repository path, e.g. `library/nginx`.
    public var repository: String
    public var tag: String?
    /// A pinned digest (`sha256:…`). Pinned images never have updates.
    public var digest: String?

    public static let dockerHub = "registry-1.docker.io"

    public init(registry: String, repository: String, tag: String? = nil, digest: String? = nil) {
        self.registry = registry
        self.repository = repository
        self.tag = tag
        self.digest = digest
    }

    /// Parses an image reference. Returns nil for anything that isn't a plain reference
    /// (unresolved `${VAR}`, spaces, invalid characters).
    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty, rest.count <= 512,
              rest.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 }), !rest.contains("$") else { return nil }

        var digest: String?
        if let at = rest.firstIndex(of: "@") {
            digest = String(rest[rest.index(after: at)...])
            rest = String(rest[..<at])
            guard let value = digest, Self.isValidDigest(value) else { return nil }
        }
        var tag: String?
        if let colon = rest.lastIndex(of: ":"), !rest[colon...].contains("/") {
            tag = String(rest[rest.index(after: colon)...])
            rest = String(rest[..<colon])
            guard let value = tag, Self.isValidTag(value) else { return nil }
        }

        var components = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty }) else { return nil }
        var registry = Self.dockerHub
        if components.count > 1, let first = components.first,
           first.contains(".") || first.contains(":") || first == "localhost" {
            registry = first.lowercased()
            components.removeFirst()
        }
        if registry == "docker.io" || registry == "index.docker.io" { registry = Self.dockerHub }
        if registry == Self.dockerHub && components.count == 1 { components.insert("library", at: 0) }
        let repository = components.joined(separator: "/")
        guard Self.isValidRepository(repository) else { return nil }

        self.init(registry: registry, repository: repository, tag: digest == nil ? (tag ?? "latest") : tag, digest: digest)
    }

    /// What to ask the registry for: the digest when pinned, else the tag.
    public var reference: String { digest ?? tag ?? "latest" }

    public var isPinned: Bool { digest != nil }

    public var isDockerHub: Bool { registry == Self.dockerHub }

    /// `docker.io/library/nginx:alpine`, `ghcr.io/owner/app:tag`.
    public var description: String {
        let host = isDockerHub ? "docker.io" : registry
        var text = "\(host)/\(repository)"
        if let tag { text += ":\(tag)" }
        if let digest { text += "@\(digest)" }
        return text
    }

    static func isValidTag(_ tag: String) -> Bool {
        guard let first = tag.unicodeScalars.first, tag.count <= 128 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.-"))
        return (CharacterSet.alphanumerics.contains(first) || first == "_")
            && tag.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    static func isValidDigest(_ digest: String) -> Bool {
        let parts = digest.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].count >= 32 else { return false }
        return parts[1].unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    static func isValidRepository(_ repository: String) -> Bool {
        let allowed = CharacterSet.lowercaseLetters.union(.decimalDigits).union(CharacterSet(charactersIn: "._-/"))
        return repository.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }
}
