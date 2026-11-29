import Foundation
import Testing
@testable import DockgeClient

@Suite struct HandshakeFailureTests {
    let dockge = URL(string: "https://dockge.example.com/socket.io/?EIO=4&transport=websocket")!

    @Test func redirectToCloudflareAccessLogin() {
        let error = HandshakeFailure.classify(
            statusCode: 302,
            headers: ["Location": "https://myteam.cloudflareaccess.com/cdn-cgi/access/login/dockge.example.com?kid=abc"],
            url: dockge
        )
        #expect(error == .cloudflareAccessLogin(host: "myteam.cloudflareaccess.com"))
    }

    @Test func redirectToAccessPathOnSameHost() {
        let error = HandshakeFailure.classify(statusCode: 302, headers: ["location": "/cdn-cgi/access/login"], url: dockge)
        #expect(error == .cloudflareAccessLogin(host: "dockge.example.com"))
    }

    @Test func followedRedirectEndsOnLoginPage() {
        let login = URL(string: "https://myteam.cloudflareaccess.com/cdn-cgi/access/login/dockge.example.com")!
        let error = HandshakeFailure.classify(statusCode: 200, headers: ["Content-Type": "text/html"], url: login)
        #expect(error == .cloudflareAccessLogin(host: "myteam.cloudflareaccess.com"))
    }

    @Test func forbiddenByAccessWithAServiceToken() {
        let error = HandshakeFailure.classify(statusCode: 403, headers: ["CF-RAY": "8a1b", "Server": "cloudflare", "cf-access-error": "1"], url: dockge)
        #expect(error == .cloudflareAccessDenied)
    }

    @Test func otherRejectionsStayGeneric() {
        #expect(HandshakeFailure.classify(statusCode: 404, headers: [:], url: dockge) == .handshakeRejected(statusCode: 404))
        #expect(HandshakeFailure.classify(statusCode: 403, headers: ["Server": "nginx"], url: dockge) == .handshakeRejected(statusCode: 403))
    }

    @Test func messagesExplainWhatToDo() {
        let login = DockgeError.cloudflareAccessLogin(host: "myteam.cloudflareaccess.com").errorDescription ?? ""
        #expect(login.contains("Service Auth"))
        #expect((DockgeError.cloudflareAccessDenied.errorDescription ?? "").contains("service token"))
    }
}

@Suite struct VersionSupportTests {
    @Test func classifiesVersions() {
        #expect(Dockge.VersionSupport(version: Dockge.supportedVersion) == .supported)
        #expect(Dockge.VersionSupport(version: "1.5.0-beta.1") == .supported)
        #expect(Dockge.VersionSupport(version: "1.5.3") == .supported) // patch releases are fine
        #expect(Dockge.VersionSupport(version: "1.6.0") == .newer("1.6.0"))
        #expect(Dockge.VersionSupport(version: "2.0.0") == .newer("2.0.0"))
        #expect(Dockge.VersionSupport(version: "1.4.2") == .older("1.4.2"))
        #expect(Dockge.VersionSupport(version: nil) == .unknown)
    }
}
