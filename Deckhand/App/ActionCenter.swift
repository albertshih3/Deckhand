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
        enum CodingKeys: String, CodingKey {
            case id, key, serverName, action, startedAt, finishedAt, outcome, output
            case wasRunning, isReconnecting
        }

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
        /// Whether the stack was running when the action started (decides the progress plan).
        var wasRunning = false
        /// True while an interrupted action reconnects and its result is being checked.
        var isReconnecting = false

        /// A short, friendly line for what's happening now ("Pulling 2 of 4 images…").
        var status: String {
            isReconnecting ? String(localized: "Reconnecting…") : progress.status(for: action)
        }

        var isRunning: Bool { outcome == nil }
        /// Running, or being reconciled after an interruption: still shown in progress and
        /// blocks a second action on the same stack.
        var isActive: Bool { outcome == nil || isReconnecting }
        var title: String { action.summary(for: key.ref.name) }
        /// Row title: in-progress wording while running, reconnecting or waiting for a check,
        /// and the finished summary (e.g. "Updated immich") only once the result is known.
        var displayTitle: String {
            isActive || outcome == .interrupted ? action.inProgressTitle(for: key.ref.name) : title
        }

        init(key: Key, serverName: String, action: StackAction, startedAt: Date) {
            self.key = key
            self.serverName = serverName
            self.action = action
            self.startedAt = startedAt
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            key = try container.decode(Key.self, forKey: .key)
            serverName = try container.decode(String.self, forKey: .serverName)
            action = try container.decode(StackAction.self, forKey: .action)
            startedAt = try container.decode(Date.self, forKey: .startedAt)
            finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
            outcome = try container.decodeIfPresent(Outcome.self, forKey: .outcome)
            output = try container.decodeIfPresent(String.self, forKey: .output) ?? ""
            wasRunning = try container.decodeIfPresent(Bool.self, forKey: .wasRunning) ?? false
            isReconnecting = try container.decodeIfPresent(Bool.self, forKey: .isReconnecting) ?? false
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(key, forKey: .key)
            try container.encode(serverName, forKey: .serverName)
            try container.encode(action, forKey: .action)
            try container.encode(startedAt, forKey: .startedAt)
            try container.encodeIfPresent(finishedAt, forKey: .finishedAt)
            try container.encodeIfPresent(outcome, forKey: .outcome)
            try container.encode(output, forKey: .output)
            try container.encode(wasRunning, forKey: .wasRunning)
            try container.encode(isReconnecting, forKey: .isReconnecting)
        }
    }

    /// Lifecycle callbacks (background continuation, notifications), wired by `AppModel`.
    struct Hooks {
        var willStart: @MainActor (Activity) async -> Void = { _ in }
        var progress: @MainActor (Activity) -> Void = { _ in }
        var didFinish: @MainActor (Activity) -> Void = { _ in }
    }

    @ObservationIgnored var hooks = Hooks()
    /// Polling intervals for checking interrupted actions; tests inject short ones.
    @ObservationIgnored var reconcileConfiguration = ReconcileMonitor.Configuration()
    /// How long to wait for a dropped connection to come back before giving up.
    @ObservationIgnored var reconnectTimeout: Duration = .seconds(120)
    /// Injectable clock for suspension-aware waits (tests jump it forward).
    @ObservationIgnored var clockNow: @Sendable () -> Date = { Date() }
    @ObservationIgnored private let store: ActivityStore?
    @ObservationIgnored private var reconciling: Set<Activity.ID> = []
    /// Final outcomes use up the one-time `didFinish` hook.
    @ObservationIgnored private var didFinishIDs: Set<Activity.ID> = []
    /// An `.interrupted` finish ends the run and notifies once, but leaves the final hook for
    /// the later real result from `reconcile`.
    @ObservationIgnored private var interruptedNotifiedIDs: Set<Activity.ID> = []

    /// `store` keeps the history across launches (nil for previews). Actions that were
    /// still running when Deckhand last quit are marked interrupted until checked.
    init(store: ActivityStore? = nil) {
        self.store = store
        activities = (store?.load() ?? []).map { activity in
            var activity = activity
            if activity.outcome == nil { activity.outcome = .interrupted }
            activity.isReconnecting = false
            return activity
        }
    }

    private(set) var activities: [Activity] = []
    /// Changes when an action finishes; drives haptics.
    private(set) var completionCount = 0
    private(set) var lastFailure: Activity?

    /// Actions running or being reconciled. Includes reconnecting actions so the UI shows
    /// them in progress and a second action on the stack isn't allowed.
    var running: [Activity] { activities.filter(\.isActive) }
    var finished: [Activity] { activities.filter { !$0.isActive } }

    func runningAction(for ref: StackRef, server: UUID) -> StackAction? {
        runningActivity(for: ref, server: server)?.action
    }

    func runningActivity(for ref: StackRef, server: UUID) -> Activity? {
        activities.first { $0.isActive && $0.key == Key(server: server, ref: ref) }
    }

    func activity(id: Activity.ID) -> Activity? {
        activities.first { $0.id == id }
    }

    func clearFinished() {
        activities.removeAll { !$0.isActive }
        persist()
    }

    /// Forgets finished actions of a server that was deleted (their output can contain anything
    /// the stack printed), and withdraws their notifications.
    func removeHistory(server: UUID) {
        let removed = activities.filter { $0.key.server == server && !$0.isActive }.map(\.id.uuidString)
        activities.removeAll { $0.key.server == server && !$0.isActive }
        persist()
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: removed)
    }

    /// Interrupted actions on `server` whose result hasn't been checked yet.
    func needsReconciliation(server: UUID) -> Bool {
        activities.contains { $0.key.server == server && $0.outcome == .interrupted && !$0.isReconnecting }
    }

    /// True while `server` has an action running or being reconciled.
    func isActive(server: UUID) -> Bool {
        activities.contains { $0.key.server == server && $0.isActive }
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
        if runningAction(for: ref, server: session.id) != nil {
            let reason = String(localized: "Another action is already running on this stack.")
            return await recordFailure(action, on: ref, in: session, reason: reason)
        }

        let wasRunning = session.stacks.first { $0.ref == ref }?.status == .running
        let plan = action.progressPlan(isRunning: wasRunning)
        var activity = Activity(key: key, serverName: session.config.name, action: action, startedAt: .now)
        activity.wasRunning = wasRunning
        activities.insert(activity, at: 0)
        persist()
        let id = activity.id

        let output = session.terminal(TerminalName.compose(ref))
        await hooks.willStart(activity)
        let collector = Task { [weak self] in
            var tracker = ComposeProgressTracker(plan: plan)
            for await event in output {
                guard case .output(let text) = event else { continue }
                tracker.feed(text)
                guard let self else { continue }
                self.update(id) {
                    $0.output = tracker.text
                    $0.progress = tracker.progress
                }
                if let snapshot = self.activity(id: id) { self.hooks.progress(snapshot) }
            }
        }
        defer { collector.cancel() }

        let notConnected = String(localized: "Not connected to \(session.config.name).")
        var sent: Outcome?
        var attempt = 0
        while sent == nil, attempt < 2 {
            attempt += 1
            do {
                try await session.withConnection(operation)
                sent = .succeeded
            } catch DockgeError.notConnected {
                // The call threw before anything was sent (no connection / dead socket guard).
                // Wait for a connection and try once more; only a second failure is a failure.
                if attempt < 2 {
                    if session.isConnected {
                        session.reconnect()
                    } else {
                        session.start()
                    }
                    guard await waitUntilConnected(session) else {
                        sent = .failed(notConnected)
                        break
                    }
                } else {
                    sent = .failed(notConnected)
                }
            } catch {
                sent = Self.outcome(for: error)
            }
        }
        var outcome = sent ?? .failed(notConnected)

        if outcome == .interrupted {
            // The operation was sent and Dockge is (probably) still running it. Keep the
            // activity in progress in a "reconnecting" state, reconnect, then check the result.
            update(id) { $0.isReconnecting = true }
            if let snapshot = self.activity(id: id) { hooks.progress(snapshot) }
            // Don't trust a stale `.connected` phase from the socket that just failed: start
            // a fresh connection, then wait for it (awake time only) before checking Dockge.
            session.reconnect()
            if await waitUntilReady(session) {
                outcome = await reconcileActivity(id, in: session)
            } else {
                outcome = .interrupted
            }
        }

        // Let the final output lines land before closing the record.
        if outcome != .interrupted {
            try? await Task.sleep(for: .milliseconds(150))
        }
        finish(id, outcome: outcome)
        return outcome
    }

    private func recordFailure(_ action: StackAction, on ref: StackRef, in session: ServerSession, reason: String) async -> Outcome {
        var activity = Activity(key: Key(server: session.id, ref: ref), serverName: session.config.name, action: action, startedAt: .now)
        activity.outcome = .failed(reason)
        activity.finishedAt = .now
        activity.wasRunning = session.stacks.first { $0.ref == ref }?.status == .running
        activities.insert(activity, at: 0)
        persist()
        await hooks.willStart(activity)
        completionCount += 1
        lastFailure = activity
        persist()
        if let snapshot = self.activity(id: activity.id), didFinishIDs.insert(activity.id).inserted {
            hooks.didFinish(snapshot)
        }
        return .failed(reason)
    }

    private func finish(_ id: Activity.ID, outcome: Outcome) {
        update(id) {
            $0.outcome = outcome
            $0.finishedAt = $0.finishedAt ?? .now
            $0.isReconnecting = false
        }
        completionCount += 1
        if case .failed = outcome { lastFailure = activity(id: id) }
        persist()
        guard let finished = activity(id: id) else { return }
        if outcome == .interrupted {
            // Ends the run and may post "still running" once; the later real result still
            // needs to reach AppModel, so don't consume the final-outcome hook here.
            if interruptedNotifiedIDs.insert(id).inserted { hooks.didFinish(finished) }
        } else if didFinishIDs.insert(id).inserted {
            hooks.didFinish(finished)
        }
    }

    /// Classifies an operation error. After the operation was sent, connection-level errors
    /// mean "interrupted" (Dockge may be running it); only a Dockge reply is a real failure.
    nonisolated static func outcome(for error: any Error) -> Outcome {
        guard let dockge = error as? DockgeError else {
            return .interrupted // a transport / other non-Dockge error after sending
        }
        switch dockge {
        case .server(let message):
            return .failed(message)
        case .disconnected, .heartbeatTimeout, .notConnected, .timeout:
            return .interrupted
        default:
            return .failed(dockge.errorDescription ?? String(describing: dockge))
        }
    }

    func dismissFailure() { lastFailure = nil }

    // MARK: Checking interrupted actions

    private func waitUntilConnected(_ session: ServerSession) async -> Bool {
        let poll = Duration.milliseconds(250)
        let timeout = AwakeClock.seconds(reconnectTimeout)
        var clock = AwakeClock(pollInterval: poll, now: clockNow)
        while !session.isConnected {
            guard clock.elapsed < timeout, !Task.isCancelled else { return false }
            session.start()
            try? await Task.sleep(for: poll)
            clock.tick()
        }
        return true
    }

    private func waitUntilReady(_ session: ServerSession) async -> Bool {
        let poll = Duration.milliseconds(250)
        let timeout = AwakeClock.seconds(reconnectTimeout)
        var clock = AwakeClock(pollInterval: poll, now: clockNow)
        while !(session.isConnected && session.lastUpdated != nil && !session.isShowingSnapshot) {
            guard clock.elapsed < timeout, !Task.isCancelled else { return false }
            session.start()
            try? await Task.sleep(for: poll)
            clock.tick()
        }
        return true
    }

    /// Polls the stack's compose terminal until Dockge deleted it (empty for 8 s) or it stopped
    /// changing (120 s), feeding the buffer to a progress tracker, then judges the result.
    private func reconcileActivity(_ id: Activity.ID, in session: ServerSession) async -> Outcome {
        guard let activity = self.activity(id: id) else { return .unknown }
        let ref = activity.key.ref
        let action = activity.action
        let plan = action.progressPlan(isRunning: activity.wasRunning)
        let result = await ReconcileMonitor.watch(configuration: reconcileConfiguration, now: clockNow, fetch: {
            try? await session.withConnection {
                try await $0.terminalBuffer(TerminalName.compose(ref), agent: ref.agent)
            }
        }, onBuffer: { [weak self] buffer in
            guard let self else { return }
            var tracker = ComposeProgressTracker(plan: plan)
            tracker.feed(buffer)
            let text = tracker.text
            self.update(id) {
                if text.count > $0.output.count { $0.output = text }
                $0.progress = tracker.progress
            }
            if let snapshot = self.activity(id: id) { self.hooks.progress(snapshot) }
        })
        try? await session.refresh()
        try? await Task.sleep(for: .milliseconds(500))

        var screen = ANSIScreen(maxLines: 2_000)
        screen.feed(result.output)
        let rendered = screen.text
        let existing = self.activity(id: id)?.output ?? ""
        let output = rendered.count >= existing.count ? rendered : existing
        let status = session.stacks.first { $0.ref == ref }?.status
        let outcome = Self.judge(action, status: status, output: output, ended: result.end == .ended)
        update(id) {
            if output.count > $0.output.count { $0.output = output }
        }
        return outcome
    }

    /// Finds out how interrupted actions on `session`'s server ended: once connected, it waits
    /// for each stack's compose terminal to finish, then compares the stack's status with
    /// what the action should have produced.
    func reconcile(in session: ServerSession) async {
        let pending = activities.filter {
            $0.key.server == session.id && $0.outcome == .interrupted && !reconciling.contains($0.id) && !$0.isReconnecting
        }
        guard !pending.isEmpty else { return }
        reconciling.formUnion(pending.map(\.id))
        for activity in pending {
            update(activity.id) { $0.isReconnecting = true }
            if let snapshot = self.activity(id: activity.id) { hooks.progress(snapshot) }
        }
        defer { reconciling.subtract(pending.map(\.id)) }

        session.start()
        guard await waitUntilReady(session) else {
            for activity in pending {
                update(activity.id) { $0.isReconnecting = false }
                if let snapshot = self.activity(id: activity.id) { hooks.progress(snapshot) }
            }
            persist()
            return
        }

        for activity in pending {
            let outcome = await reconcileActivity(activity.id, in: session)
            update(activity.id) {
                $0.outcome = outcome
                $0.finishedAt = $0.finishedAt ?? .now
                $0.isReconnecting = false
            }
            persist()
            if let finished = self.activity(id: activity.id), didFinishIDs.insert(activity.id).inserted {
                hooks.didFinish(finished)
            }
        }
    }

    /// The likely outcome of an action from the stack's status afterwards and its output.
    /// If the terminal never ended (still pulling / unchanged / timed out), update, deploy
    /// and restart can't be declared successful from status alone.
    nonisolated static func judge(_ action: StackAction, status: StackStatus?, output: String, ended: Bool = true) -> Outcome {
        let lowered = output.lowercased()
        if lowered.contains("error response from daemon") || lowered.contains("error:") {
            let line = output.split(separator: "\n").last { $0.lowercased().contains("error") }
            return .failed(line.map { String($0).trimmingCharacters(in: .whitespaces) } ?? String(localized: "The action reported an error."))
        }
        switch action {
        case .delete:
            return status == nil ? .succeeded : .unknown
        case .start:
            return status == .running ? .succeeded : .unknown
        case .restart, .deploy:
            guard ended else { return .unknown }
            return status == .running ? .succeeded : .unknown
        case .stop:
            return status == .exited || status == .createdStack ? .succeeded : .unknown
        case .down:
            return status == .createdFile ? .succeeded : .unknown
        case .update:
            // Update only pulls when the stack is stopped, so either state is fine — but only
            // after the terminal ended; a still-running pull must not be called updated.
            guard ended else { return .unknown }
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
