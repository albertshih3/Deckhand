import Foundation
import UserNotifications
import Observation
import DeckhandKit

/// A compose action a user can run on a stack.
enum StackAction: String, CaseIterable, Identifiable, Sendable, Codable {
    case start, stop, restart, update, down, delete, deploy

    var id: Self { self }

    var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .stop: String(localized: "Stop")
        case .restart: String(localized: "Restart")
        case .update: String(localized: "Update")
        case .down: String(localized: "Stop and Remove")
        case .delete: String(localized: "Delete Stack")
        case .deploy: String(localized: "Deploy")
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
        case .deploy: String(localized: "Deploying…")
        }
    }

    /// "Updating immich", for rows and the system's background-task title.
    func inProgressTitle(for stack: String) -> String {
        switch self {
        case .start: String(localized: "Starting \(stack)")
        case .stop: String(localized: "Stopping \(stack)")
        case .restart: String(localized: "Restarting \(stack)")
        case .update: String(localized: "Updating \(stack)")
        case .down: String(localized: "Removing containers for \(stack)")
        case .delete: String(localized: "Deleting \(stack)")
        case .deploy: String(localized: "Deploying \(stack)")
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
        case .deploy: String(localized: "Deployed \(stack)")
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
        case .deploy: String(localized: "Couldn't deploy \(stack)")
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
        case .deploy: "paperplane"
        }
    }

    var isDestructive: Bool { self == .down || self == .delete }

    /// How the action's compose steps are weighted in its progress. Dockge's update pulls,
    /// then runs `up` only if the stack is running.
    func progressPlan(isRunning: Bool) -> ComposeProgress.Plan {
        switch self {
        case .update: isRunning ? .pullThenApply : .pull
        default: .apply
        }
    }
}

/// Runs stack actions and keeps a history for the Activity tab.
@MainActor
@Observable
final class ActionCenter {
    struct Key: Hashable, Sendable, Codable {
        var server: UUID
        var ref: StackRef
    }

    enum Outcome: Hashable, Codable {
        case succeeded
        case failed(String)
        /// The connection dropped (or Deckhand was closed) before Dockge replied; the action
        /// keeps running on the server. Deckhand checks the result when it can reconnect.
        case interrupted
        /// Deckhand couldn't tell how an interrupted action ended.
        case unknown
    }

    struct Activity: Identifiable, Hashable, Codable {
        var id = UUID()
        let key: Key
        let serverName: String
        let action: StackAction
        let startedAt: Date
        var finishedAt: Date?
        var outcome: Outcome?
        var output = ""
        /// Parsed from the compose output as it arrives (not saved).
        var progress = ComposeProgress()

        enum CodingKeys: String, CodingKey {
            case id, key, serverName, action, startedAt, finishedAt, outcome, output
        }

        /// A short, friendly line for what's happening now ("Pulling 2 of 4 images…").
        var status: String { progress.status(for: action) }

        var isRunning: Bool { outcome == nil }
        var title: String { action.summary(for: key.ref.name) }
    }

    /// Lifecycle callbacks (background continuation, notifications), wired by `AppModel`.
    struct Hooks {
        var willStart: @MainActor (Activity) async -> Void = { _ in }
        var progress: @MainActor (Activity.ID, _ fraction: Double, _ status: String) -> Void = { _, _, _ in }
        var didFinish: @MainActor (Activity) -> Void = { _ in }
    }

    @ObservationIgnored var hooks = Hooks()
    @ObservationIgnored private let store: ActivityStore?
    @ObservationIgnored private var reconciling: Set<Activity.ID> = []

    /// `store` keeps the history across launches (nil for previews). Actions that were
    /// still running when Deckhand last quit are marked interrupted until checked.
    init(store: ActivityStore? = nil) {
        self.store = store
        activities = (store?.load() ?? []).map { activity in
            var activity = activity
            if activity.outcome == nil { activity.outcome = .interrupted }
            return activity
        }
    }

    private(set) var activities: [Activity] = []
    /// Changes when an action finishes; drives haptics.
    private(set) var completionCount = 0
    private(set) var lastFailure: Activity?

    var running: [Activity] { activities.filter(\.isRunning) }
    var finished: [Activity] { activities.filter { !$0.isRunning } }

    func runningAction(for ref: StackRef, server: UUID) -> StackAction? {
        runningActivity(for: ref, server: server)?.action
    }

    func runningActivity(for ref: StackRef, server: UUID) -> Activity? {
        activities.first { $0.isRunning && $0.key == Key(server: server, ref: ref) }
    }

    func activity(id: Activity.ID) -> Activity? {
        activities.first { $0.id == id }
    }

    func clearFinished() {
        activities.removeAll { !$0.isRunning }
        persist()
    }

    /// Forgets finished actions of a server that was deleted (their output can contain anything
    /// the stack printed), and withdraws their notifications.
    func removeHistory(server: UUID) {
        let removed = activities.filter { $0.key.server == server && !$0.isRunning }.map(\.id.uuidString)
        activities.removeAll { $0.key.server == server && !$0.isRunning }
        persist()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: removed)
    }

    /// Interrupted actions on `server` whose result hasn't been checked yet.
    func needsReconciliation(server: UUID) -> Bool {
        activities.contains { $0.key.server == server && $0.outcome == .interrupted }
    }

    private func persist() {
        store?.save(activities)
    }

    /// Runs `action` on `ref`, streaming compose output into the activity log.
    @discardableResult
    func perform(_ action: StackAction, on ref: StackRef, in session: ServerSession) async -> Outcome {
        await run(action, on: ref, in: session) { connection in
            switch action {
            case .start: try await connection.startStack(ref)
            case .stop: try await connection.stopStack(ref)
            case .restart: try await connection.restartStack(ref)
            case .update: try await connection.updateStack(ref)
            case .down: try await connection.downStack(ref)
            case .delete: try await connection.deleteStack(ref)
            case .deploy:
                // Deploying needs the files; use deploy(_:composeYAML:composeENV:isNew:in:).
                let detail = try await connection.stack(ref)
                try? await connection.leaveLogs(ref) // getStack's side effect
                try await connection.deployStack(ref, composeYAML: detail.composeYAML, composeENV: detail.composeENV, isNew: false)
            }
        }
    }

    /// Saves the files and runs `docker compose up -d` (Dockge's deploy), as a background-capable action.
    @discardableResult
    func deploy(_ ref: StackRef, composeYAML: String, composeENV: String, isNew: Bool, in session: ServerSession) async -> Outcome {
        await run(.deploy, on: ref, in: session) { connection in
            try await connection.deployStack(ref, composeYAML: composeYAML, composeENV: composeENV, isNew: isNew)
        }
    }

    private func run(_ action: StackAction, on ref: StackRef, in session: ServerSession,
                     _ operation: @escaping @Sendable (DockgeConnection) async throws -> Void) async -> Outcome {
        let key = Key(server: session.id, ref: ref)
        guard runningAction(for: ref, server: session.id) == nil else { return .failed(String(localized: "Another action is already running on this stack.")) }

        let activity = Activity(key: key, serverName: session.config.name, action: action, startedAt: .now)
        activities.insert(activity, at: 0)
        persist()
        let id = activity.id

        let output = session.terminal(TerminalName.compose(ref))
        let plan = action.progressPlan(isRunning: session.stacks.first { $0.ref == ref }?.status == .running)
        await hooks.willStart(activity)
        let collector = Task { [weak self] in
            var tracker = ComposeProgressTracker(plan: plan)
            for await event in output {
                guard case .output(let text) = event else { continue }
                tracker.feed(text)
                self?.update(id) {
                    $0.output = tracker.text
                    $0.progress = tracker.progress
                }
                if let status = self?.activity(id: id)?.status {
                    self?.hooks.progress(id, tracker.progress.fraction, status)
                }
            }
        }
        defer { collector.cancel() }

        let outcome: Outcome
        do {
            try await session.withConnection(operation)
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
        persist()
        if let finished = self.activity(id: id) { hooks.didFinish(finished) }
        if outcome == .interrupted {
            Task { await reconcile(in: session) }
        }
        return outcome
    }

    func dismissFailure() { lastFailure = nil }

    // MARK: Checking interrupted actions

    /// Finds out how interrupted actions on `session`'s server ended: once connected, it waits
    /// for the stack's compose output to stop changing, then compares the stack's status
    /// with what the action should have produced.
    func reconcile(in session: ServerSession) async {
        let pending = activities.filter {
            $0.key.server == session.id && $0.outcome == .interrupted && !reconciling.contains($0.id)
        }
        guard !pending.isEmpty else { return }
        reconciling.formUnion(pending.map(\.id))
        defer { reconciling.subtract(pending.map(\.id)) }

        // Wait (up to 2 minutes) for a connection and a stack list.
        let connectDeadline = ContinuousClock.now + .seconds(120)
        while !(session.isConnected && session.lastUpdated != nil && !session.isShowingSnapshot) {
            guard ContinuousClock.now < connectDeadline else { return }
            try? await Task.sleep(for: .seconds(1))
        }

        for activity in pending {
            let ref = activity.key.ref
            var lastBuffer: String?
            var stableSince = ContinuousClock.now
            let deadline = ContinuousClock.now + .seconds(600)
            // Output that hasn't changed for 8 seconds means compose is done.
            while ContinuousClock.now < deadline {
                let buffer = try? await session.withConnection {
                    try await $0.terminalBuffer(TerminalName.compose(ref), agent: ref.agent)
                }
                if buffer != lastBuffer {
                    lastBuffer = buffer
                    stableSince = ContinuousClock.now
                } else if ContinuousClock.now - stableSince >= .seconds(8) {
                    break
                }
                try? await Task.sleep(for: .seconds(2))
            }
            try? await session.refresh()
            try? await Task.sleep(for: .milliseconds(500))

            var screen = ANSIScreen(maxLines: 2_000)
            if let lastBuffer { screen.feed(lastBuffer) }
            let output = screen.text
            let status = session.stacks.first { $0.ref == ref }?.status
            let outcome = Self.judge(activity.action, status: status, output: output)
            update(activity.id) {
                if output.count > $0.output.count { $0.output = output }
                $0.outcome = outcome
                $0.finishedAt = $0.finishedAt ?? .now
            }
            persist()
            if let finished = self.activity(id: activity.id) { hooks.didFinish(finished) }
        }
    }

    /// The likely outcome of an action from the stack's status afterwards and its output.
    nonisolated static func judge(_ action: StackAction, status: StackStatus?, output: String) -> Outcome {
        let lowered = output.lowercased()
        if lowered.contains("error response from daemon") || lowered.contains("error:") {
            let line = output.split(separator: "\n").last { $0.lowercased().contains("error") }
            return .failed(line.map { String($0).trimmingCharacters(in: .whitespaces) } ?? String(localized: "The action reported an error."))
        }
        switch action {
        case .delete:
            return status == nil ? .succeeded : .unknown
        case .start, .restart, .deploy:
            return status == .running ? .succeeded : .unknown
        case .stop:
            return status == .exited || status == .createdStack ? .succeeded : .unknown
        case .down:
            return status == .createdFile ? .succeeded : .unknown
        case .update:
            // Update only pulls when the stack is stopped, so either state is fine.
            return status == .running || status == .exited ? .succeeded : .unknown
        }
    }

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
