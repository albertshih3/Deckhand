import SwiftUI
import DeckhandKit

extension StackStatus {
    var title: String {
        switch self {
        case .running: String(localized: "Running")
        case .exited: String(localized: "Stopped")
        case .createdStack: String(localized: "Created")
        case .createdFile: String(localized: "Not Deployed")
        case .unknown: String(localized: "Unknown")
        }
    }

    var color: Color {
        switch self {
        case .running: .green
        case .exited: .secondary
        case .createdStack: .orange
        case .createdFile: .blue
        case .unknown: .gray
        }
    }

    var symbol: String {
        switch self {
        case .running: "play.circle.fill"
        case .exited: "stop.circle.fill"
        case .createdStack: "pause.circle.fill"
        case .createdFile: "doc.circle.fill"
        case .unknown: "questionmark.circle.fill"
        }
    }

    /// The list section a stack appears in.
    var group: StackGroup {
        switch self {
        case .running: .running
        case .exited, .createdStack: .stopped
        case .createdFile: .notDeployed
        case .unknown: .other
        }
    }

    var isRunning: Bool { self == .running }

    /// "Partially Running" when only some services are up.
    func title(health: StackHealth?) -> String {
        if isRunning, let health, health.isPartial { return String(localized: "Partially Running") }
        return title
    }

    func color(health: StackHealth?) -> Color {
        if isRunning, let health, health.hasProblems { return .orange }
        return color
    }
}

/// A published port from a compose `ports` entry: "8080:80", "127.0.0.1:8080:80/tcp", "53:53/udp".
struct PublishedPort: Hashable {
    let published: String
    let target: String

    init?(_ entry: String) {
        let withoutProtocol = entry.split(separator: "/").first.map(String.init) ?? entry
        let parts = withoutProtocol.split(separator: ":").map(String.init)
        guard parts.count >= 2, let target = parts.last else { return nil }
        published = parts[parts.count - 2]
        self.target = target
    }

    var description: String {
        published == target ? String(localized: "Port \(published)") : "\(published) → \(target)"
    }

    func url(host: String) -> URL? {
        guard Int(published) != nil else { return nil }
        return URL(string: "http://\(host):\(published)")
    }
}

/// Image names in compact rows: drop the registry and owner ("immich-server:release").
/// The full reference stays available in the service's context menu.
enum ImageDisplayName {
    static func short(_ image: String) -> String {
        let trimmed = image.trimmingCharacters(in: .whitespaces)
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}

enum StackGroup: Int, CaseIterable, Identifiable {
    case running, stopped, notDeployed, other

    var id: Self { self }

    var title: String {
        switch self {
        case .running: String(localized: "Running")
        case .stopped: String(localized: "Stopped")
        case .notDeployed: String(localized: "Not Deployed")
        case .other: String(localized: "Other")
        }
    }
}

/// Container status strings from Dockge (`running`, `healthy`, `exited`, …).
struct ServiceState {
    let raw: String

    var title: String {
        switch raw.lowercased() {
        case "running": String(localized: "Running")
        case "healthy": String(localized: "Healthy")
        case "unhealthy": String(localized: "Unhealthy")
        case "starting": String(localized: "Starting")
        case "exited": String(localized: "Exited")
        case "created": String(localized: "Created")
        case "restarting": String(localized: "Restarting")
        case "paused": String(localized: "Paused")
        case "dead": String(localized: "Dead")
        case "": String(localized: "Not Running")
        default: raw.capitalized
        }
    }

    /// A heart for containers with a health check.
    var healthSymbol: String? {
        switch raw.lowercased() {
        case "healthy": "heart.fill"
        case "unhealthy": "heart.slash.fill"
        default: nil
        }
    }

    var color: Color {
        switch raw.lowercased() {
        case "running", "healthy": .green
        case "starting", "restarting", "created", "paused": .orange
        case "unhealthy", "dead": .red
        default: .secondary
        }
    }
}

/// A status dot that scales with Dynamic Type and never relies on color alone.
struct StatusDot: View {
    let color: Color
    let label: String

    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(.caption2))
            .imageScale(.small)
            .foregroundStyle(color)
            .accessibilityLabel(label)
    }
}
