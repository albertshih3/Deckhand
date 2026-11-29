import Foundation
import Observation
import DeckhandKit

/// A compose action a user can run on a stack.
enum StackAction: String, CaseIterable, Identifiable, Sendable {
    case start, stop, restart, update, down, delete

    var id: Self { self }

    var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .stop: String(localized: "Stop")
        case .restart: String(localized: "Restart")
        case .update: String(localized: "Update")
        case .down: String(localized: "Stop and Remove")
        case .delete: String(localized: "Delete Stack")
        }
    }

    var progressTitle: String {
        switch self {
        case .start: String(localized: "Starting…")
        case .stop: String(localized: "Stopping…")
        case .restart: String(localized: "Restarting…")
        case .update: String(localized: "Updating…")
        case .down: String(localized: "Removing Containers…")
        case .delete: String(localized: "Deleting…")
        }
    }

    func summary(for stack: String) -> String {
        switch self {
        case .start: String(localized: "Started \(stack)")
        case .stop: String(localized: "Stopped \(stack)")
        case .restart: String(localized: "Restarted \(stack)")
        case .update: String(localized: "Updated \(stack)")
        case .down: String(localized: "Removed containers for \(stack)")
        case .delete: String(localized: "Deleted \(stack)")
        }
    }

    func failureTitle(for stack: String) -> String {
        switch self {
        case .start: String(localized: "Couldn't start \(stack)")
        case .stop: String(localized: "Couldn't stop \(stack)")
        case .restart: String(localized: "Couldn't restart \(stack)")
        case .update: String(localized: "Couldn't update \(stack)")
        case .down: String(localized: "Couldn't remove containers for \(stack)")
        case .delete: String(localized: "Couldn't delete \(stack)")
        }
    }

    var systemImage: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .restart: "arrow.clockwise"
        case .update: "arrow.down.circle"
        case .down: "xmark.circle"
        case .delete: "trash"
        }
    }

    var isDestructive: Bool { self == .down || self == .delete }
}

/// Runs stack actions and keeps a history for the Activity tab.
@MainActor
@Observable
final class ActionCenter {
    struct Key: Hashable, Sendable {
        var server: UUID
        var ref: StackRef
    }

    enum Outcome: Hashable {
        case succeeded
        case failed(String)
        /// The connection dropped before Dockge replied; the action keeps running on the server.
        case interrupted
    }

    struct Activity: Identifiable, Hashable {
        let id = UUID()
        let key: Key
        let serverName: String
        let action: StackAction
        let startedAt: Date
        var finishedAt: Date?
        var outcome: Outcome?
        var output = ""

        var isRunning: Bool { outcome == nil }
        var title: String { action.summary(for: key.ref.name) }
    }

    /// Lifecycle callbacks (background continuation, notifications), wired by `AppModel`.
    struct Hooks {
        var willStart: @MainActor (Activity) async -> Void = { _ in }
        var progress: @MainActor (Activity.ID, _ fraction: Double, _ latestLine: String?) -> Void = { _, _, _ in }
        var didFinish: @MainActor (Activity) -> Void = { _ in }
    }

    @ObservationIgnored var hooks = Hooks()

    private(set) var activities: [Activity] = []
    /// Changes when an action finishes; drives haptics.
    private(set) var completionCount = 0
    private(set) var lastFailure: Activity?

    var running: [Activity] { activities.filter(\.isRunning) }
    var finished: [Activity] { activities.filter { !$0.isRunning } }

    func runningAction(for ref: StackRef, server: UUID) -> StackAction? {
        activities.first { $0.isRunning && $0.key == Key(server: server, ref: ref) }?.action
    }

    func activity(id: Activity.ID) -> Activity? {
        activities.first { $0.id == id }
    }

    func clearFinished() {
        activities.removeAll { !$0.isRunning }
    }

    /// Runs `action` on `ref`, streaming compose output into the activity log.
    @discardableResult
    func perform(_ action: StackAction, on ref: StackRef, in session: ServerSession) async -> Outcome {
        let key = Key(server: session.id, ref: ref)
        guard runningAction(for: ref, server: session.id) == nil else { return .failed(String(localized: "Another action is already running on this stack.")) }

        let activity = Activity(key: key, serverName: session.config.name, action: action, startedAt: .now)
        activities.insert(activity, at: 0)
        let id = activity.id

        let output = session.terminal(TerminalName.compose(ref))
        await hooks.willStart(activity)
        let collector = Task { [weak self] in
            var screen = ANSIScreen(maxLines: 2_000)
            var chunks = 0
            for await event in output {
                guard case .output(let text) = event else { continue }
                screen.feed(text)
                chunks += 1
                self?.update(id) { $0.output = screen.text }
                // Compose doesn't report totals; approach 95% as output arrives.
                let fraction = min(0.95, 1 - pow(0.85, Double(chunks)))
                let latest = screen.lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                self?.hooks.progress(id, fraction, latest?.trimmingCharacters(in: .whitespaces))
            }
        }
        defer { collector.cancel() }

        let outcome: Outcome
        do {
            try await session.withConnection { connection in
                switch action {
                case .start: try await connection.startStack(ref)
                case .stop: try await connection.stopStack(ref)
                case .restart: try await connection.restartStack(ref)
                case .update: try await connection.updateStack(ref)
                case .down: try await connection.downStack(ref)
                case .delete: try await connection.deleteStack(ref)
                }
            }
            outcome = .succeeded
        } catch DockgeError.disconnected(_), DockgeError.heartbeatTimeout {
            outcome = .interrupted
        } catch {
            outcome = .failed((error as? any LocalizedError)?.errorDescription ?? error.localizedDescription)
        }

        // Let the final output lines land before closing the record.
        try? await Task.sleep(for: .milliseconds(150))
        update(id) {
            $0.outcome = outcome
            $0.finishedAt = .now
        }
        completionCount += 1
        if case .failed = outcome { lastFailure = self.activity(id: id) }
        if let finished = self.activity(id: id) { hooks.didFinish(finished) }
        return outcome
    }

    func dismissFailure() { lastFailure = nil }

    private func update(_ id: Activity.ID, _ change: (inout Activity) -> Void) {
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        change(&activities[index])
    }
}

/// Pinned stacks, per server, stored on this device.
@MainActor
@Observable
final class FavoritesStore {
    private var pinned: [String: Set<String>]
    private static let key = "deckhand.favorites"

    init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]
        pinned = stored.mapValues(Set.init)
    }

    func isPinned(_ ref: StackRef, server: UUID) -> Bool {
        pinned[server.uuidString]?.contains(Self.token(ref)) == true
    }

    func toggle(_ ref: StackRef, server: UUID) {
        let token = Self.token(ref)
        var set = pinned[server.uuidString] ?? []
        if set.contains(token) { set.remove(token) } else { set.insert(token) }
        pinned[server.uuidString] = set
        persist()
    }

    func removeAll(server: UUID) {
        pinned[server.uuidString] = nil
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(pinned.mapValues { Array($0).sorted() }, forKey: Self.key)
    }

    private static func token(_ ref: StackRef) -> String { "\(ref.agent)/\(ref.name)" }
}
