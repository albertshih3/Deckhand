import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Plain HTTP requests, abstracted so registry and GitHub clients can be tested with canned replies.
public protocol HTTPFetching: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// An ephemeral URLSession: no cookies or cache on disk, short timeouts.
public struct URLSessionFetcher: HTTPFetching {
    private let session: URLSession

    public init(timeout: TimeInterval = 20) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 3
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RegistryError.unexpectedResponse("not HTTP") }
        return (data, http)
    }
}

public enum RegistryError: Error, Sendable, Hashable {
    /// The registry wants credentials (a private image); Deckhand only checks public images.
    case unauthorized
    /// Too many requests (e.g. Docker Hub's anonymous limit, GitHub's 60/hour).
    case rateLimited
    case notFound
    /// The registry answered without a `Docker-Content-Digest`.
    case noDigest
    case unexpectedResponse(String)
}
