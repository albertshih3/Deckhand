import Foundation
import DeckhandKit

/// A summary passed when the run ends.
struct BackgroundRunSummary: Equatable {
    let id: UUID
    let server: UUID
    let failed: Bool
}

/// The system's continued-processing task, hidden behind a protocol so the run logic and
/// tests don't import BackgroundTasks.
@MainActor
protocol BackgroundTaskDriving: AnyObject {
    /// Called when the system expires the task early (user cancelled or resource pressure).
    var onExpired: ((UUID) -> Void)? { get set }
    func begin(runID: UUID, title: String, subtitle: String)
    func update(runID: UUID, fraction: Double, title: String, subtitle: String)
    func complete(runID: UUID, success: Bool)
    /// Expiration: update the system card's title/subtitle, then call `setTaskCompleted`.
    func completeExpired(runID: UUID, title: String, subtitle: String)
}

/// The Live Activity, hidden behind a protocol so the run logic and tests don't import ActivityKit.
@MainActor
protocol LiveActivityDriving: AnyObject {
    func start(runID: UUID, serverName: String, accent: String, content: ActionActivityContent)
    func update(runID: UUID, content: ActionActivityContent)
    func finish(runID: UUID, content: ActionActivityContent)
    /// Ends activities left over from a previous process (called once on launch).
    func endLeftoverActivities()
}

/// Owns the one "run" that covers all in-flight actions: one background task and one Live
/// Activity, started with the first action and ended when nothing is running, reconciling
/// or queued. Actions started while a run is live join it. Platform-free and testable.
@MainActor
final class BackgroundRunCoordinator {
    struct Configuration: Equatable {
        var heartbeatInterval: Duration = .seconds(3)
        var activityUpdateInterval: Duration = .seconds(1)
        var heartbeatStep: Double = 0.001
    }

    private struct QueueEntry: Equatable {
        let server: UUID
        let ref: StackRef
        var action: StackAction = .update
        var name: String { ref.name }
        var activityID: UUID?
        var status: ActivityQueueStatus = .waiting
    }

    private struct PendingPlan {
        var serverName: String
        var refs: [StackRef]
    }

    var configuration = Configuration()
    var accentProvider: () -> String = { UserDefaults.standard.string(forKey: StorageKeys.accent) ?? AccentChoice.teal.rawValue }
    var onRunEnded: ((BackgroundRunSummary) -> Void)?
    var onBusyChanged: (() -> Void)?

    private let taskDriver: any BackgroundTaskDriving
    private let activityDriver: any LiveActivityDriving

    private(set) var runID: UUID?
    private var runServer: UUID?
    private var runServerName = ""
    private var runStartedAt = Date()
    private var entries: [QueueEntry] = []
    private var runActivities: [ActionCenter.Activity] = []
    private var pendingPlans: [UUID: PendingPlan] = [:]

    private var expired = false
    private var runFailed = false
    private var lastSent: ContinuousClock.Instant?
    private var lastSentStateKey = ""
    private var lastContent: ActionActivityContent?
    private var lastTaskFraction = 0.0
    private var lastTaskTitle = ""
    private var lastTaskSubtitle = ""

    private var imageStats: [UUID: (done: Int, total: Int)] = [:]
    private var containerStats: [UUID: Int] = [:]
    private var heartbeatTask: Task<Void, Never>?
    private var pendingActivityTask: Task<Void, Never>?
    private var pendingActivityContent: ActionActivityContent?
    private var pendingActivityID: UUID?

    init(taskDriver: any BackgroundTaskDriving, activityDriver: any LiveActivityDriving) {
        self.taskDriver = taskDriver
        self.activityDriver = activityDriver
        taskDriver.onExpired = { [weak self] id in self?.handleExpiration(id) }
    }

    // MARK: Queue / busy

    /// The batch's stacks are known up front, so the Live Activity can show its queue before
    /// the first action starts.
    func planBatch(server: UUID, serverName: String, refs: [StackRef]) {
        guard !refs.isEmpty else { return }
        if runID != nil {
            // A plan for another server whose action joins the live run brings its queue too.
            if let pending = pendingPlans.removeValue(forKey: server) {
                entries.append(contentsOf: pending.refs.map { QueueEntry(server: server, ref: $0) })
            }
            entries.append(contentsOf: refs.map { QueueEntry(server: server, ref: $0) })
        } else if var existing = pendingPlans[server] {
            existing.refs.append(contentsOf: refs)
            existing.serverName = serverName
            pendingPlans[server] = existing
        } else {
            pendingPlans[server] = PendingPlan(serverName: serverName, refs: refs)
        }
        onBusyChanged?()
    }

    /// Queued work (a batch waiting to start its next stack). Pending plans are per server,
    /// so one server's plan can't hide or steal another's.
    func hasQueuedWork(server: UUID) -> Bool {
        if let pending = pendingPlans[server], !pending.refs.isEmpty { return true }
        return entries.contains { $0.server == server && $0.status == .waiting }
    }

    /// Stacks planned or waiting in a batch but not started yet, across all servers.
    func queuedStacks() -> Set<ActionCenter.Key> {
        var keys = Set<ActionCenter.Key>()
        for (server, plan) in pendingPlans {
            for ref in plan.refs { keys.insert(.init(server: server, ref: ref)) }
        }
        for entry in entries where entry.status == .waiting {
            keys.insert(.init(server: entry.server, ref: entry.ref))
        }
        return keys
    }

    // MARK: Action lifecycle

    func actionWillStart(_ activity: ActionCenter.Activity) {
        if runID == nil {
            beginRun(with: activity)
            onBusyChanged?()
            return
        }
        if let pending = pendingPlans.removeValue(forKey: activity.key.server) {
            entries.append(contentsOf: pending.refs.map { QueueEntry(server: activity.key.server, ref: $0) })
        }
        let index = upsertEntry(for: activity)
        entries[index].activityID = activity.id
        entries[index].action = activity.action
        entries[index].status = .running
        runActivities.append(activity)
        recordStats(activity)
        if let content = makeContent() {
            sendBackgroundProgress(content)
            sendActivity(content, activityID: activity.id, force: true)
        }
        onBusyChanged?()
    }

    func actionProgress(_ activity: ActionCenter.Activity) {
        guard runID != nil, let index = runActivities.firstIndex(where: { $0.id == activity.id }) else { return }
        runActivities[index] = activity
        recordStats(activity)
        guard let content = makeContent() else { return }
        sendBackgroundProgress(content)
        sendActivity(content, activityID: activity.id, force: false)
    }

    func actionFinished(_ activity: ActionCenter.Activity) {
        // Only activities that started in this run may change it. A reconcile of an old
        // interrupted action is handled by AppModel but must not touch the live run.
        guard runID != nil, let index = runActivities.firstIndex(where: { $0.id == activity.id }) else { return }
        runActivities[index] = activity
        recordStats(activity)
        // Finishing matches by activityID only; matching a waiting entry by stack name is
        // only for actionWillStart.
        if let entryIndex = entries.firstIndex(where: { $0.activityID == activity.id }) {
            entries[entryIndex].status = queueStatus(for: activity.outcome)
        }
        if case .failed = activity.outcome { runFailed = true }

        let stillWorking = entries.contains { $0.status == .waiting || $0.status == .running }
            || runActivities.contains { $0.outcome == nil }
        if !stillWorking {
            endRun(lastActivity: activity)
            return
        }
        if let content = makeContent() {
            sendBackgroundProgress(content)
            sendActivity(content, activityID: activity.id, force: true)
        }
        onBusyChanged?()
    }

    func handleExpiration(_ id: UUID) {
        guard id == runID, !expired else { return }
        expired = true
        heartbeatTask?.cancel()
        heartbeatTask = nil
        let server = runServerName
        let title = String(localized: "Still running on \(server)")
        let subtitle = String(localized: "The action continues on the server.")
        taskDriver.completeExpired(runID: id, title: title, subtitle: subtitle)
    }

    // MARK: Run lifecycle

    private func beginRun(with activity: ActionCenter.Activity) {
        runID = activity.id
        runServer = activity.key.server
        runServerName = activity.serverName
        runStartedAt = activity.startedAt
        entries = []
        if let plan = pendingPlans.removeValue(forKey: activity.key.server) {
            entries = plan.refs.map { QueueEntry(server: activity.key.server, ref: $0) }
        }
        runActivities = []
        expired = false
        runFailed = false
        lastSent = nil
        lastSentStateKey = ""
        lastContent = nil
        lastTaskFraction = 0
        lastTaskTitle = ""
        lastTaskSubtitle = ""
        imageStats = [:]
        containerStats = [:]

        let index = upsertEntry(for: activity)
        entries[index].activityID = activity.id
        entries[index].action = activity.action
        entries[index].status = .running
        runActivities.append(activity)
        recordStats(activity)

        let content = makeContent() ?? ActivitySampleContent.running()
        let title = taskTitle(for: content)
        let subtitle = runServerName
        lastTaskTitle = title
        lastTaskSubtitle = subtitle
        taskDriver.begin(runID: activity.id, title: title, subtitle: subtitle)
        activityDriver.start(runID: activity.id, serverName: runServerName, accent: accentProvider(), content: content)
        lastSent = .now
        lastSentStateKey = stateKey(for: content, activityID: activity.id)
        lastContent = content
        startHeartbeat()
    }

    private func endRun(lastActivity: ActionCenter.Activity) {
        guard let id = runID else { return }
        let finalContent = makeFinalContent(lastActivity: lastActivity)
        let success = !runFailed
        taskDriver.complete(runID: id, success: success)
        activityDriver.finish(runID: id, content: finalContent)
        let summary = BackgroundRunSummary(id: id, server: runServer ?? lastActivity.key.server, failed: runFailed)

        heartbeatTask?.cancel()
        heartbeatTask = nil
        pendingActivityTask?.cancel()
        pendingActivityTask = nil
        pendingActivityContent = nil
        pendingActivityID = nil
        runID = nil
        runServer = nil
        entries = []
        runActivities = []
        expired = false
        runFailed = false
        lastContent = finalContent
        lastSent = .now
        onRunEnded?(summary)
        onBusyChanged?()
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let interval = self?.configuration.heartbeatInterval ?? .seconds(3)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self?.heartbeat()
            }
        }
    }

    /// Keeps the system's progress moving a tiny amount (and refreshes the Live Activity's
    /// staleDate) while work is really in progress, so a long layer doesn't look stalled.
    private func heartbeat() {
        guard let runID, !expired else { return }
        guard let content = makeContent() else { return }
        switch content.phase {
        case .running, .reconnecting: break
        case .succeeded, .failed, .unknown: return
        }
        let next = min(0.99, max(lastTaskFraction, content.fraction) + configuration.heartbeatStep)
        lastTaskFraction = next
        lastTaskTitle = taskTitle(for: content)
        lastTaskSubtitle = content.status.isEmpty ? runServerName : content.status
        taskDriver.update(runID: runID, fraction: next, title: lastTaskTitle, subtitle: lastTaskSubtitle)
        activityDriver.update(runID: runID, content: content)
        lastSent = .now
        lastContent = content
    }

    // MARK: Queue helpers

    private func upsertEntry(for activity: ActionCenter.Activity) -> Int {
        if let index = entryIndex(for: activity) { return index }
        entries.append(QueueEntry(server: activity.key.server, ref: activity.key.ref, activityID: activity.id, status: .running))
        return entries.count - 1
    }

    private func entryIndex(for activity: ActionCenter.Activity) -> Int? {
        entries.firstIndex { $0.activityID == activity.id }
            ?? entries.firstIndex {
                $0.server == activity.key.server && $0.ref == activity.key.ref
                    && ($0.status == .waiting || $0.status == .running)
            }
            ?? entries.lastIndex { $0.server == activity.key.server && $0.ref == activity.key.ref }
    }

    private func queueStatus(for outcome: ActionCenter.Outcome?) -> ActivityQueueStatus {
        switch outcome {
        case .succeeded: .done
        case .failed: .failed
        case .interrupted, .unknown: .unknown
        case nil: .running
        }
    }

    private func recordStats(_ activity: ActionCenter.Activity) {
        let progress = activity.progress
        switch progress.phase {
        case .pulling, .downloading, .extracting:
            if progress.total > 0 {
                let previous = imageStats[activity.id]
                let done = max(previous?.done ?? 0, progress.completed)
                let total = max(previous?.total ?? 0, progress.total)
                imageStats[activity.id] = (min(done, total), total)
            }
        default:
            break
        }
        if progress.containers > 0 {
            containerStats[activity.id] = max(containerStats[activity.id] ?? 0, progress.containers)
        }
    }

    // MARK: Content

    private func makeContent(final: Bool = false, lastActivity: ActionCenter.Activity? = nil) -> ActionActivityContent? {
        guard runID != nil else { return nil }
        let active = runActivities.last { $0.outcome == nil }
        let unconfirmed = runActivities.filter { $0.outcome == .unknown || $0.outcome == .interrupted }
        let finishedActivity = lastActivity ?? runActivities.last
        let current: ActionCenter.Activity?
        if final, let firstUnconfirmed = unconfirmed.first {
            current = firstUnconfirmed
        } else if final {
            current = finishedActivity
        } else {
            current = active ?? finishedActivity
        }
        guard let current else { return nil }
        let isBatch = entries.count > 1

        let phase: ActionActivityContent.Phase
        let title: String
        let status: String
        let allUpdates = entries.allSatisfy { $0.action == .update }
        if final {
            if runFailed {
                let failed = runActivities.last { if case .failed = $0.outcome { return true } else { return false } }
                let failureMessage: String
                if case .failed(let message) = failed?.outcome { failureMessage = message } else { failureMessage = String(localized: "The action reported an error.") }
                phase = .failed(failureMessage)
                title = (failed ?? current).action.failureTitle(for: (failed ?? current).key.ref.name)
                if isBatch {
                    let doneCount = entries.filter { $0.status == .done }.count
                    let failedCount = entries.filter { $0.status == .failed }.count
                    let unknownCount = entries.filter { $0.status == .unknown }.count
                    var parts: [String] = []
                    if doneCount > 0 { parts.append(doneCount == 1 ? String(localized: "1 done") : String(localized: "\(doneCount) done")) }
                    if failedCount > 0 { parts.append(failedCount == 1 ? String(localized: "1 failed") : String(localized: "\(failedCount) failed")) }
                    if unknownCount > 0 { parts.append(unknownCount == 1 ? String(localized: "1 to check") : String(localized: "\(unknownCount) to check")) }
                    status = parts.joined(separator: ", ")
                } else {
                    status = failureMessage
                }
            } else if !unconfirmed.isEmpty {
                phase = .unknown
                if unconfirmed.count == 1 {
                    title = String(localized: "Check \(unconfirmed[0].key.ref.name)")
                } else {
                    title = String(localized: "Check \(unconfirmed.count) stacks")
                }
                status = String(localized: "Result unknown")
            } else {
                phase = .succeeded
                let doneCount = entries.filter { $0.status == .done }.count
                title = isBatch
                    ? (allUpdates ? String(localized: "Updated \(doneCount) stacks")
                                  : String(localized: "Finished \(doneCount) stacks"))
                    : current.action.summary(for: current.key.ref.name)
                status = isBatch
                    ? (doneCount == 1 ? String(localized: "1 done") : String(localized: "\(doneCount) done"))
                    : String(localized: "Done")
            }
        } else if let active {
            phase = active.isReconnecting ? .reconnecting : .running
            title = active.action.inProgressTitle(for: active.key.ref.name)
            status = active.isReconnecting ? String(localized: "Reconnecting…") : active.status
        } else {
            phase = .running
            if let waiting = entries.first(where: { $0.status == .waiting }) {
                title = waiting.action.inProgressTitle(for: waiting.name)
            } else {
                title = current.action.inProgressTitle(for: current.key.ref.name)
            }
            status = String(localized: "Waiting…")
        }

        let computedOverall = overallFraction(current: current)
        var fraction = max(lastContent?.fraction ?? 0, computedOverall)
        if final {
            if case .succeeded = phase { fraction = max(fraction, 1) }
        } else {
            fraction = min(fraction, 0.99)
        }
        fraction = min(1, max(0, fraction))

        let stageFraction: Double
        if final, case .succeeded = phase { stageFraction = 1 } else { stageFraction = current.progress.fraction }
        let stages = ActivityStageMath.stages(action: current.action.rawValue, wasRunning: current.wasRunning, fraction: stageFraction)

        // A finished batch must not show the last stack's own image/container count.
        let stats = final && isBatch ? nil : imageStats[current.id]
        let imagesDone = stats?.done ?? 0
        let imagesTotal = stats?.total ?? 0
        let containers = final && isBatch ? 0 : max(containerStats[current.id] ?? 0, current.progress.containers)

        let storedQueue = queueItems()
        let queueDone = entries.filter { $0.status == .done }.count
        let queueFailed = entries.filter { $0.status == .failed }.count
        let queueUnknown = entries.filter { $0.status == .unknown }.count
        let queueWaiting = entries.filter { $0.status == .waiting }.count
        let finishedAt: Date? = final ? (current.finishedAt ?? .now) : nil

        return ActionActivityContent(
            stack: current.key.ref.name,
            action: current.action.rawValue,
            title: title,
            status: status,
            fraction: fraction,
            stages: stages,
            imagesDone: imagesDone,
            imagesTotal: imagesTotal,
            containers: containers,
            queue: storedQueue,
            queueTotal: max(entries.count, 1),
            queueDone: queueDone,
            queueFailed: queueFailed,
            queueUnknown: queueUnknown,
            queueWaiting: queueWaiting,
            startedAt: runStartedAt,
            finishedAt: finishedAt,
            phase: phase
        )
    }

    private func makeFinalContent(lastActivity: ActionCenter.Activity) -> ActionActivityContent {
        makeContent(final: true, lastActivity: lastActivity) ?? ActivitySampleContent.succeeded()
    }

    private func overallFraction(current: ActionCenter.Activity) -> Double {
        guard entries.count > 1 else { return current.progress.fraction }
        var sum = 0.0
        for entry in entries {
            switch entry.status {
            case .done, .failed, .unknown:
                sum += 1
            case .running:
                if let id = entry.activityID, let activity = runActivities.first(where: { $0.id == id }) {
                    sum += activity.progress.fraction
                }
            case .waiting:
                break
            }
        }
        return min(1, max(0, sum / Double(max(1, entries.count))))
    }

    /// Up to 5 queue entries around the active one, for the batch chips.
    private func queueItems() -> [ActivityQueueItem] {
        let all = entries.map { ActivityQueueItem(name: $0.name, status: $0.status) }
        guard all.count > 5 else { return all }
        let activeIndex = entries.firstIndex { $0.status == .running || $0.status == .waiting } ?? (entries.count - 1)
        let start = max(0, min(activeIndex - 2, entries.count - 5))
        return Array(all[start..<(start + 5)])
    }

    // MARK: Sending

    private func taskTitle(for content: ActionActivityContent) -> String {
        if entries.count > 1 {
            return entries.allSatisfy { $0.action == .update }
                ? String(localized: "Updating \(entries.count) stacks")
                : String(localized: "Working on \(entries.count) stacks")
        }
        return content.title
    }

    private func sendBackgroundProgress(_ content: ActionActivityContent) {
        guard let runID else { return }
        let fraction = min(0.99, max(lastTaskFraction, content.fraction))
        let title = taskTitle(for: content)
        let subtitle = content.status.isEmpty ? runServerName : content.status
        guard fraction != lastTaskFraction || title != lastTaskTitle || subtitle != lastTaskSubtitle || lastTaskTitle.isEmpty else { return }
        lastTaskFraction = fraction
        lastTaskTitle = title
        lastTaskSubtitle = subtitle
        taskDriver.update(runID: runID, fraction: fraction, title: title, subtitle: subtitle)
    }

    private func stateKey(for content: ActionActivityContent, activityID: UUID) -> String {
        let phase: String
        switch content.phase {
        case .running: phase = "running"
        case .reconnecting: phase = "reconnecting"
        case .succeeded: phase = "succeeded"
        case .failed: phase = "failed"
        case .unknown: phase = "unknown"
        }
        return "\(activityID.uuidString)|\(phase)|\(content.title)|\(content.queueDone)/\(content.queueTotal)"
    }

    private func sendActivity(_ content: ActionActivityContent, activityID: UUID, force: Bool) {
        guard runID != nil else { return }
        let key = stateKey(for: content, activityID: activityID)
        let now = ContinuousClock.now
        let due = lastSent.map { now - $0 >= configuration.activityUpdateInterval } ?? true
        if force || key != lastSentStateKey || due {
            pendingActivityTask?.cancel()
            pendingActivityTask = nil
            pendingActivityContent = nil
            pendingActivityID = nil
            lastSent = now
            lastSentStateKey = key
            lastContent = content
            activityDriver.update(runID: runID!, content: content)
        } else {
            pendingActivityContent = content
            pendingActivityID = activityID
            guard pendingActivityTask == nil else { return }
            let remaining = configuration.activityUpdateInterval - (now - (lastSent ?? now))
            pendingActivityTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: remaining)
                guard !Task.isCancelled else { return }
                self?.flushPendingActivity()
            }
        }
    }

    private func flushPendingActivity() {
        pendingActivityTask = nil
        guard let runID, let content = pendingActivityContent, let id = pendingActivityID else { return }
        pendingActivityContent = nil
        pendingActivityID = nil
        lastSent = .now
        lastSentStateKey = stateKey(for: content, activityID: id)
        lastContent = content
        activityDriver.update(runID: runID, content: content)
    }
}
