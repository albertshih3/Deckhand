import SwiftUI
import DeckhandKit

/// One line describing a session's connection, used as the navigation subtitle.
struct ConnectionDescription {
    let phase: ServerSession.Phase
    let isShowingSnapshot: Bool
    let lastUpdated: Date?

    init(_ session: ServerSession) {
        phase = session.phase
        isShowingSnapshot = session.isShowingSnapshot
        lastUpdated = session.lastUpdated
    }

    var text: String {
        switch phase {
        case .connected(let resolution):
            return Self.describe(resolution)
        case .connecting:
            return String(localized: "Connecting…")
        case .needsLogin:
            return String(localized: "Sign In Required")
        case .waitingToRetry:
            if let lastUpdated {
                return String(localized: "Offline · Updated \(lastUpdated.formatted(.relative(presentation: .named)))")
            }
            return String(localized: "Offline")
        case .idle, .stopped:
            return String(localized: "Not Connected")
        }
    }

    var isProblem: Bool {
        switch phase {
        case .needsLogin, .waitingToRetry: true
        default: false
        }
    }

    static func describe(_ resolution: EndpointResolution) -> String {
        switch (resolution.endpoint.kind, resolution.reason) {
        case (.local, .wifiRuleMatched(let network)):
            String(localized: "Local · \(network)")
        case (.local, _):
            String(localized: "Local")
        case (.remote, _):
            String(localized: "Remote")
        }
    }
}
